import AppKit
import CoreGraphics
import Darwin

private enum QuotaSource: CaseIterable {
    case codex
    case antigravity

    var title: String {
        switch self {
        case .codex: "Codex"
        case .antigravity: "Antigravity · Gemini"
        }
    }

    var cacheKey: String {
        switch self {
        case .codex: "lastQuotaSnapshot"
        case .antigravity: "lastAntigravityQuotaSnapshot"
        }
    }

    var iconKind: QuotaSection.IconKind {
        switch self {
        case .codex: .codex
        case .antigravity: .antigravity
        }
    }

    var historyKey: String {
        switch self {
        case .codex: "codex"
        case .antigravity: "antigravity"
        }
    }

    func read() throws -> QuotaReading {
        switch self {
        case .codex: try CodexQuota.read()
        case .antigravity: try AntigravityQuota.read()
        }
    }
}

final class QuotaBattery: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private static let codexEnabledKey = "codexEnabled"
    private static let trendRangeKey = "weeklyTrendRange"
    private static let codexPollInterval: TimeInterval = 180
    private static let maximumInputIdleTime: TimeInterval = 180

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let details = QuotaDetailsController()
    private let history = QuotaHistoryStore()
    private var antigravityWatcher: AntigravityStatusLineWatcher?
    private var dismissalMonitors: [Any] = []
    private var snapshots: [QuotaSource: QuotaSnapshot] = [:]
    private var messages: [QuotaSource: String] = [:]
    private var refreshing: Set<QuotaSource> = []
    private var codexPollTimer: Timer?
    private var lastCodexQuery: TimeInterval?
    private var isCodexEnabled = false
    private var trendRange: WeeklyTrendRange = .week

    private var activeSources: [QuotaSource] {
        isCodexEnabled ? [.codex, .antigravity] : [.antigravity]
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let button = statusItem.button else { return }
        isCodexEnabled = UserDefaults.standard.bool(forKey: Self.codexEnabledKey)
        if let savedRange = UserDefaults.standard.string(forKey: Self.trendRangeKey),
           let parsedRange = WeeklyTrendRange(rawValue: savedRange) {
            trendRange = parsedRange
        }
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.target = self
        button.action = #selector(statusItemClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.setAccessibilityHelp("点击查看额度详情")
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        popover.contentViewController = details
        details.isCodexEnabled = isCodexEnabled
        details.refresh = { [weak self] in self?.refreshManually() }
        details.toggleCodex = { [weak self] enabled in self?.setCodexEnabled(enabled) }
        details.selectTrendRange = { [weak self] range in self?.setTrendRange(range) }

        for source in QuotaSource.allCases {
            if let data = UserDefaults.standard.data(forKey: source.cacheKey),
               let snapshot = try? JSONDecoder().decode(QuotaSnapshot.self, from: data) {
                snapshots[source] = snapshot
                if let weekly = snapshot.quota.window(minutes: 10_080) {
                    history.record(sourceKey: source.historyKey, window: weekly, at: snapshot.checkedAt)
                }
            }
            let initialMessage = source == .codex ? "活跃时自动刷新" : "等待 agy 同步，或点击刷新"
            messages[source] = cachedMessage(for: source) ?? initialMessage
        }
        if let cached = AntigravityQuota.readStatusLineCache() {
            applyAntigravityStatusLine(cached, render: false)
        }
        show()
        antigravityWatcher = AntigravityStatusLineWatcher { [weak self] reading in
            DispatchQueue.main.async { [weak self] in
                self?.applyAntigravityStatusLine(reading)
            }
        }
        if isCodexEnabled {
            pollCodexWhenActive()
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake(_:)), name: NSWorkspace.didWakeNotification, object: nil
        )
    }

    private func setCodexEnabled(_ enabled: Bool) {
        guard isCodexEnabled != enabled else { return }
        isCodexEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.codexEnabledKey)
        details.isCodexEnabled = enabled
        if enabled {
            pollCodexWhenActive()
        } else {
            codexPollTimer?.invalidate()
            codexPollTimer = nil
        }
        details.isRefreshing = !refreshing.intersection(activeSources).isEmpty
        show()
    }

    @objc private func toggleCodexFromMenu(_ sender: NSMenuItem) {
        setCodexEnabled(!isCodexEnabled)
    }

    private func setTrendRange(_ range: WeeklyTrendRange) {
        guard trendRange != range else { return }
        trendRange = range
        UserDefaults.standard.set(range.rawValue, forKey: Self.trendRangeKey)
        show()
    }

    private func cachedMessage(for source: QuotaSource) -> String? {
        guard let snapshot = snapshots[source], snapshot.displayableQuota != nil else { return nil }
        let isToday = Calendar.current.isDateInToday(snapshot.checkedAt)
        let timeFormatter = DateFormatter()
        timeFormatter.dateFormat = isToday ? "HH:mm" : "M/d HH:mm"
        let timeStr = timeFormatter.string(from: snapshot.checkedAt)
        if source == .antigravity {
            return snapshot.passive == true ? "\(timeStr) 同步" : "\(timeStr) 手动"
        }
        return "\(timeStr) 更新"
    }

    private func applyAntigravityStatusLine(_ reading: AntigravityQuota.StatusLineReading, render: Bool = true) {
        let logUpdated = history.ingestAntigravityLog()
        if let existing = snapshots[.antigravity],
           let existingQuota = existing.displayableQuota {
            if reading.updatedAt <= existing.checkedAt {
                if logUpdated && render { show() }
                return
            }
            if isStalePassiveReading(reading.quota, comparedTo: existingQuota) {
                if logUpdated && render { show() }
                return
            }
        }
        let merged = mergePartialAntigravityWindows(reading.quota, updatedAt: reading.updatedAt)
        save(QuotaSnapshot(quota: merged, checkedAt: reading.updatedAt, passive: true), for: .antigravity)
        messages[.antigravity] = cachedMessage(for: .antigravity)
        if render { show() }
    }

    private func isStalePassiveReading(_ incoming: QuotaReading, comparedTo existing: QuotaReading) -> Bool {
        if let oldWeekly = existing.window(minutes: 10_080),
           let newWeekly = incoming.window(minutes: 10_080),
           let oldReset = oldWeekly.resetsAt, let newReset = newWeekly.resetsAt {
            if newReset < oldReset.addingTimeInterval(-60) {
                return true
            }
            if abs(newReset.timeIntervalSince(oldReset)) <= 60 && newWeekly.remaining > oldWeekly.remaining + 0.05 {
                return true
            }
        }
        if let old5h = existing.window(minutes: 300),
           let new5h = incoming.window(minutes: 300),
           let oldReset = old5h.resetsAt, let newReset = new5h.resetsAt,
           newReset < oldReset.addingTimeInterval(-60) {
            return true
        }
        return false
    }

    private func mergePartialAntigravityWindows(_ incoming: QuotaReading, updatedAt: Date) -> QuotaReading {
        guard incoming.windows.count < 2,
              let existing = snapshots[.antigravity],
              let previous = existing.displayableQuota else {
            return incoming
        }
        var byDuration: [Int: QuotaWindow] = [:]
        for window in previous.windows {
            guard let minutes = window.windowDurationMins else { continue }
            let notExpired = window.resetsAt.map { $0 > updatedAt } ?? true
            if notExpired { byDuration[minutes] = window }
        }
        for window in incoming.windows {
            if let minutes = window.windowDurationMins { byDuration[minutes] = window }
        }
        let ordered = [300, 10_080].compactMap { byDuration[$0] }
        return ordered.isEmpty ? incoming : QuotaReading(windows: ordered)
    }

    private func show() {
        let minuteNow = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970 / 60) * 60)
        let sections = activeSources.map { source in
            let snapshot = snapshots[source]
            let windows = snapshot?.displayableQuota?.windows ?? []
            let weeklyTrend: WeeklyTrendData? = windows.first(where: { $0.windowDurationMins == 10_080 }).map { weekly in
                WeeklyTrendData(
                    points: history.points(for: source.historyKey),
                    currentRemaining: weekly.remaining,
                    resetsAt: weekly.resetsAt,
                    now: max(minuteNow, snapshot?.checkedAt ?? minuteNow),
                    range: trendRange
                )
            }
            let hasWindows = !windows.isEmpty
            let statusNote = hasWindows ? cachedMessage(for: source) : nil
            let emptyMessage = hasWindows ? nil : messages[source]
            return QuotaSection(title: source.title,
                                icon: source.iconKind,
                                windows: windows,
                                weeklyTrend: weeklyTrend,
                                statusNote: statusNote,
                                message: emptyMessage)
        }
        if let contentSize = details.show(sections),
           popover.contentSize != contentSize {
            popover.contentSize = contentSize
        }
        guard let button = statusItem.button else { return }
        let codex = isCodexEnabled ? snapshots[.codex]?.displayableQuota?.window(minutes: 10_080) : nil
        let gemini = snapshots[.antigravity]?.displayableQuota
        button.image = Self.statusImage(codex: codex?.percent,
                                        showCodex: isCodexEnabled,
                                        geminiFiveHour: gemini?.window(minutes: 300)?.percent,
                                        geminiWeekly: gemini?.window(minutes: 10_080)?.percent)
        let description = sections.map { section in
            let windows = section.windows.map { "\($0.name)剩余 \($0.percent)%" }
            let note = section.statusNote ?? section.message
            return ([section.title] + windows + [note].compactMap { $0 }).joined(separator: " · ")
        }.joined(separator: "\n")
        button.toolTip = description
        button.setAccessibilityLabel(description)
    }

    private func refreshManually() {
        for source in activeSources { refresh(source) }
    }

    private func pollCodexWhenActive() {
        guard isCodexEnabled else {
            codexPollTimer?.invalidate()
            codexPollTimer = nil
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let remainingDelay = lastCodexQuery.map { Self.codexPollInterval - (now - $0) } ?? 0
        if remainingDelay <= 0 && Self.hasRecentLocalInput() {
            refresh(.codex)
        }

        codexPollTimer?.invalidate()
        let delay = remainingDelay > 0 ? remainingDelay : Self.codexPollInterval
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            self?.pollCodexWhenActive()
        }
        codexPollTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private static func hasRecentLocalInput() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              session["kCGSSessionOnConsoleKey"] as? Bool == true,
              session["kCGSessionLoginDoneKey"] as? Bool == true,
              session["CGSSessionScreenIsLocked"] as? Bool != true,
              CGDisplayIsAsleep(CGMainDisplayID()) == 0,
              let anyInput = CGEventType(rawValue: UInt32.max) else { return false }

        let idleTime = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInput)
        return idleTime >= 0 && idleTime < maximumInputIdleTime
    }

    private func refresh(_ source: QuotaSource) {
        guard source != .codex || isCodexEnabled else { return }
        guard refreshing.insert(source).inserted else { return }
        if source == .codex { lastCodexQuery = ProcessInfo.processInfo.systemUptime }
        details.isRefreshing = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result { try source.read() }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.refreshing.remove(source)
                self.details.isRefreshing = !self.refreshing.intersection(self.activeSources).isEmpty
                guard source != .codex || self.isCodexEnabled else { return }
                switch result {
                case .success(let reading):
                    let passive: Bool? = source == .antigravity ? false : nil
                    self.save(QuotaSnapshot(quota: reading, checkedAt: Date(), passive: passive), for: source)
                    self.messages[source] = source == .antigravity ? self.cachedMessage(for: source) : nil
                case .failure(let error):
                    if var snapshot = self.snapshots[source], snapshot.recordFailure() {
                        self.save(snapshot, for: source)
                    }
                    self.messages[source] = self.cachedMessage(for: source)
                        ?? ((error as? QuotaError) == .cliMissing ? "未找到本机 CLI" : "暂时无法读取额度")
                }
                self.show()
            }
        }
    }

    private func save(_ snapshot: QuotaSnapshot, for source: QuotaSource) {
        snapshots[source] = snapshot
        if let data = try? JSONEncoder().encode(snapshot) {
            UserDefaults.standard.set(data, forKey: source.cacheKey)
        }
        if let weekly = snapshot.quota.window(minutes: 10_080) {
            history.record(sourceKey: source.historyKey, window: weekly, at: snapshot.checkedAt)
        }
    }

    @objc private func didWake(_ notification: Notification) {
        if isCodexEnabled {
            pollCodexWhenActive()
        }
        antigravityWatcher?.checkNow()
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        guard NSApp.currentEvent?.type == .rightMouseUp else {
            if popover.isShown {
                popover.performClose(sender)
            } else {
                popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            }
            return
        }
        popover.performClose(sender)
        let menu = NSMenu()
        let codexItem = NSMenuItem(title: "显示 Codex (GPT)", action: #selector(toggleCodexFromMenu(_:)), keyEquivalent: "")
        codexItem.target = self
        codexItem.state = isCodexEnabled ? .on : .off
        menu.addItem(codexItem)
        menu.addItem(.separator())
        let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Quota Battery"
        let quit = NSMenuItem(title: "退出 \(appName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        quit.target = NSApp
        menu.addItem(quit)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY), in: sender)
    }

    func popoverWillShow(_ notification: Notification) {
        antigravityWatcher?.checkNow()
        _ = history.ingestAntigravityLog()
        show()
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let outsideApp = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            self?.popover.performClose(nil)
        }
        let insideApp = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            if let self, event.window !== self.details.view.window,
               event.window !== self.statusItem.button?.window {
                self.popover.performClose(nil)
            }
            return event
        }
        dismissalMonitors = [outsideApp, insideApp].compactMap { $0 }
    }

    func popoverWillClose(_ notification: Notification) {
        for monitor in dismissalMonitors { NSEvent.removeMonitor(monitor) }
        dismissalMonitors.removeAll()
    }

    private static func statusImage(codex: Int?, showCodex: Bool, geminiFiveHour: Int?, geminiWeekly: Int?) -> NSImage {
        let fiveHourReading = reading(geminiFiveHour, size: 9.7)
        let weeklyReading = reading(geminiWeekly, size: 9.7)

        let inset: CGFloat = 2
        let iconGap: CGFloat = 5
        let groupGap: CGFloat = 10
        let terminalWidth: CGFloat = 17
        let antigravityWidth: CGFloat = 16

        let terminal = showCodex ? NSImage(systemSymbolName: "terminal.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .semibold)) : nil
        let codexReading = showCodex ? reading(codex, size: 13) : nil
        let codexRight = codexReading.map { inset + terminalWidth + iconGap + ceil($0.size().width) }
        let antigravityX = codexRight.map { $0 + groupGap } ?? inset
        let geminiWidth = ceil(max(fiveHourReading.size().width, weeklyReading.size().width))
        let geminiRight = antigravityX + antigravityWidth + iconGap + geminiWidth

        let image = NSImage(size: NSSize(width: geminiRight + inset, height: 22), flipped: false) { _ in
            if let codexReading, let codexRight {
                terminal?.draw(in: NSRect(x: inset, y: 4.5, width: terminalWidth, height: 13))
                drawReading(codexReading, right: codexRight, centerY: 11)
            }
            drawAntigravityMark(atX: antigravityX, y: 4)
            drawReading(fiveHourReading, right: geminiRight, centerY: 16.5)
            drawReading(weeklyReading, right: geminiRight, centerY: 5.5)
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func reading(_ value: Int?, size: CGFloat) -> NSAttributedString {
        NSAttributedString(string: value.map { "\($0)%" } ?? "--%", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold),
            .foregroundColor: NSColor.black.withAlphaComponent(value == nil ? 0.55 : 1)
        ])
    }

    private static func drawReading(_ reading: NSAttributedString, right: CGFloat, centerY: CGFloat) {
        let bounds = reading.size()
        reading.draw(at: NSPoint(x: right - bounds.width, y: centerY - bounds.height / 2))
    }

    private static func drawAntigravityMark(atX x: CGFloat, y: CGFloat) {
        func point(_ dx: CGFloat, _ dy: CGFloat) -> NSPoint { NSPoint(x: x + dx, y: y + dy) }
        let mark = NSBezierPath()
        mark.move(to: point(0, 0))
        mark.curve(to: point(8, 14), controlPoint1: point(3.6, 3.6), controlPoint2: point(3.2, 14))
        mark.curve(to: point(16, 0), controlPoint1: point(12.8, 14), controlPoint2: point(12.4, 3.6))
        mark.curve(to: point(8, 6.4), controlPoint1: point(12.4, 0), controlPoint2: point(11.6, 6.4))
        mark.curve(to: point(0, 0), controlPoint1: point(4.4, 6.4), controlPoint2: point(3.6, 0))
        mark.close()
        NSColor.black.setFill()
        mark.fill()
    }
}

// A stopped helper can close its pipe before the next request is written.
signal(SIGPIPE, SIG_IGN)

let arguments = CommandLine.arguments.dropFirst()
if arguments.contains("--check-antigravity-cache") {
    if let reading = AntigravityQuota.readStatusLineCache() {
        for window in reading.quota.windows {
            print("\(window.name) \(window.percent)%")
        }
    } else {
        FileHandle.standardError.write(Data("未找到有效的 Antigravity statusLine 缓存\n".utf8))
        exit(1)
    }
} else if arguments.contains("--check-antigravity") {
    do {
        let quota = try AntigravityQuota.read()
        for window in quota.windows {
            print("\(window.name) \(window.percent)%")
        }
    } catch {
        FileHandle.standardError.write(Data("无法读取 Antigravity Gemini 额度\n".utf8))
        exit(1)
    }
} else if arguments.contains("--check") {
    do {
        let quota = try CodexQuota.read()
        print("\(quota.percent)%")
    } catch {
        FileHandle.standardError.write(Data("无法读取 Codex 额度\n".utf8))
        exit(1)
    }
} else {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = QuotaBattery()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
