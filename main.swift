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

    private struct StatusBarKey: Equatable {
        let codex: Int?
        let showCodex: Bool
        let geminiFiveHour: Int?
        let geminiWeekly: Int?
    }

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private var details: QuotaDetailsController?
    private let history = QuotaHistoryStore()
    private var antigravityWatcher: AntigravityStatusLineWatcher?
    private var dismissalMonitors: [Any] = []
    private var snapshots: [QuotaSource: QuotaSnapshot] = [:]
    private var lastPersistedDefaultsAt: [QuotaSource: Date] = [:]
    private var messages: [QuotaSource: String] = [:]
    private var refreshing: Set<QuotaSource> = []
    private var codexPollTimer: Timer?
    private var idleReclaimWork: DispatchWorkItem?
    private var lastCodexQuery: TimeInterval?
    private var lastStatusBarKey: StatusBarKey?
    private var lastTooltip: String?
    private var isCodexEnabled = false
    private var trendRange: WeeklyTrendRange = .week
    private static let codexStatusFont = NSFont.monospacedDigitSystemFont(ofSize: 9.7, weight: .semibold)
    private static let geminiStatusFont = NSFont.monospacedDigitSystemFont(ofSize: 9.7, weight: .semibold)
    private static let geminiTagFont = NSFont.monospacedDigitSystemFont(ofSize: 9.7, weight: .medium)
    private static let fiveHourTag = NSAttributedString(string: "5h", attributes: [
        .font: geminiTagFont,
        .foregroundColor: NSColor.black.withAlphaComponent(0.55)
    ])
    private static let weeklyTag = NSAttributedString(string: "7d", attributes: [
        .font: geminiTagFont,
        .foregroundColor: NSColor.black.withAlphaComponent(0.55)
    ])
    private static let todayTimeFmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f
    }()
    private static let otherDayTimeFmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "M/d HH:mm"; return f
    }()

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
        let initialAntigravity = AntigravityQuota.readStatusLineCacheWithStamp()
        if let cached = initialAntigravity?.reading {
            applyAntigravityStatusLine(cached, render: false)
        }
        show()
        antigravityWatcher = AntigravityStatusLineWatcher(initialState: initialAntigravity) { [weak self] reading in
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
        scheduleIdleReclaim(after: 3.0)
    }

    func applicationWillTerminate(_ notification: Notification) {
        codexPollTimer?.invalidate()
        codexPollTimer = nil
        idleReclaimWork?.cancel()
        idleReclaimWork = nil
        antigravityWatcher = nil
        QuotaCLI.terminateAllProcesses()
        history.flushSync()
    }

    private func ensureDetailsController() -> QuotaDetailsController {
        if let existing = details { return existing }
        let vc = QuotaDetailsController()
        vc.isCodexEnabled = isCodexEnabled
        vc.isRefreshing = !refreshing.intersection(activeSources).isEmpty
        vc.refresh = { [weak self] in self?.refreshManually() }
        vc.toggleCodex = { [weak self] enabled in self?.setCodexEnabled(enabled) }
        vc.selectTrendRange = { [weak self] range in self?.setTrendRange(range) }
        details = vc
        popover.contentViewController = vc
        return vc
    }

    private func scheduleIdleReclaim(after delay: TimeInterval) {
        idleReclaimWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.popover.isShown else { return }
            malloc_zone_pressure_relief(nil, 0)
        }
        idleReclaimWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func setCodexEnabled(_ enabled: Bool) {
        guard isCodexEnabled != enabled else { return }
        isCodexEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.codexEnabledKey)
        details?.isCodexEnabled = enabled
        if enabled {
            pollCodexWhenActive()
        } else {
            codexPollTimer?.invalidate()
            codexPollTimer = nil
        }
        details?.isRefreshing = !refreshing.intersection(activeSources).isEmpty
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
        let timeStr = (isToday ? Self.todayTimeFmt : Self.otherDayTimeFmt).string(from: snapshot.checkedAt)
        if source == .antigravity {
            return snapshot.passive == true ? "\(timeStr) 同步" : "\(timeStr) 手动"
        }
        return "\(timeStr) 更新"
    }

    private func applyAntigravityStatusLine(_ reading: AntigravityQuota.StatusLineReading, render: Bool = true) {
        // Only ingest full history log lazily when popover is open (menu bar doesn't show history chart!)
        let logUpdated = popover.isShown ? history.ingestAntigravityLog() : false
        if let existing = snapshots[.antigravity],
           let existingQuota = existing.displayableQuota {
            if reading.updatedAt <= existing.checkedAt {
                if logUpdated && render { show() }
                return
            }
            if isStalePassiveReading(reading.quota, comparedTo: existingQuota, at: reading.updatedAt) {
                if logUpdated && render { show() }
                return
            }
        }
        let merged = mergePartialAntigravityWindows(reading.quota, updatedAt: reading.updatedAt)
        save(QuotaSnapshot(quota: merged, checkedAt: reading.updatedAt, passive: true), for: .antigravity)
        messages[.antigravity] = cachedMessage(for: .antigravity)
        if render { show() }
    }

    private func isStalePassiveReading(_ incoming: QuotaReading, comparedTo existing: QuotaReading, at now: Date) -> Bool {
        if let oldWeekly = existing.window(minutes: 10_080),
           let newWeekly = incoming.window(minutes: 10_080),
           let oldReset = oldWeekly.resetsAt, let newReset = newWeekly.resetsAt {
            // Reject transient uninitialized 100% placeholders missing gemini-5h mid-cycle
            if oldReset > now.addingTimeInterval(60)
                && oldWeekly.remaining < 99.5
                && newWeekly.remaining >= 99.9
                && incoming.window(minutes: 300) == nil {
                return true
            }
            // Reject expired old weekly cycle when current cycle is still active
            if oldReset > now && newReset <= now {
                return true
            }
            // Within the same weekly cycle, remaining quota cannot move upward
            if abs(newReset.timeIntervalSince(oldReset)) <= 60 && newWeekly.remaining > oldWeekly.remaining + 0.01 {
                return true
            }
        }
        if let old5h = existing.window(minutes: 300),
           let new5h = incoming.window(minutes: 300),
           let oldReset = old5h.resetsAt, let newReset = new5h.resetsAt {
            if oldReset > now && newReset <= now {
                return true
            }
            if let oldW = existing.window(minutes: 10_080), let newW = incoming.window(minutes: 10_080),
               abs(newW.remaining - oldW.remaining) <= 0.01 {
                if oldReset > now && oldReset <= now.addingTimeInterval(21_600) && newReset < oldReset.addingTimeInterval(-60) {
                    return true
                }
                if abs(newReset.timeIntervalSince(oldReset)) <= 60 && new5h.remaining > old5h.remaining + 0.01 {
                    return true
                }
            }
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
        // Only build expensive popover chart sections when the popover is actually created/open!
        if let vc = details {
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
            if let contentSize = vc.show(sections),
               popover.contentSize != contentSize {
                popover.contentSize = contentSize
            }
        }
        guard let button = statusItem.button else { return }
        let codex = isCodexEnabled ? snapshots[.codex]?.displayableQuota?.window(minutes: 10_080) : nil
        let gemini = snapshots[.antigravity]?.displayableQuota
        let statusKey = StatusBarKey(codex: codex?.percent,
                                     showCodex: isCodexEnabled,
                                     geminiFiveHour: gemini?.window(minutes: 300)?.percent,
                                     geminiWeekly: gemini?.window(minutes: 10_080)?.percent)
        if statusKey != lastStatusBarKey {
            lastStatusBarKey = statusKey
            button.image = Self.statusImage(codex: statusKey.codex,
                                            showCodex: statusKey.showCodex,
                                            geminiFiveHour: statusKey.geminiFiveHour,
                                            geminiWeekly: statusKey.geminiWeekly)
        }
        let description = activeSources.map { source in
            let windows = (snapshots[source]?.displayableQuota?.windows ?? []).map { "\($0.name)剩余 \($0.percent)%" }
            let note = windows.isEmpty ? messages[source] : cachedMessage(for: source)
            return ([source.title] + windows + [note].compactMap { $0 }).joined(separator: " · ")
        }.joined(separator: "\n")
        if description != lastTooltip {
            lastTooltip = description
            button.toolTip = description
            button.setAccessibilityLabel(description)
        }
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
        timer.tolerance = 15.0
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
        details?.isRefreshing = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result { try source.read() }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.refreshing.remove(source)
                self.details?.isRefreshing = !self.refreshing.intersection(self.activeSources).isEmpty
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
        let previous = snapshots[source]
        snapshots[source] = snapshot

        // Avoid redundant UserDefaults plist rewrites on identical-quota 60s passive heartbeats
        let isPassiveHeartbeatOnly = source == .antigravity
            && snapshot.passive == true
            && previous?.passive == true
            && previous?.quota == snapshot.quota
            && previous?.consecutiveFailures == snapshot.consecutiveFailures
            && lastPersistedDefaultsAt[source].map { snapshot.checkedAt.timeIntervalSince($0) < 900 } == true
        if !isPassiveHeartbeatOnly, let data = try? JSONEncoder().encode(snapshot) {
            UserDefaults.standard.set(data, forKey: source.cacheKey)
            lastPersistedDefaultsAt[source] = snapshot.checkedAt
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
                idleReclaimWork?.cancel()
                _ = ensureDetailsController()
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
        idleReclaimWork?.cancel()
        _ = ensureDetailsController()
        antigravityWatcher?.checkNow()
        _ = history.ingestAntigravityLog()
        show()
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let outsideApp = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            self?.popover.performClose(nil)
        }
        let insideApp = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            if let self, event.window !== self.details?.view.window,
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

    func popoverDidClose(_ notification: Notification) {
        // Tear down popover view controller & charts when closed so idle footprint stays minimal
        popover.contentViewController = nil
        details = nil
        scheduleIdleReclaim(after: 4.0)
    }

    private static func statusImage(codex: Int?, showCodex: Bool, geminiFiveHour: Int?, geminiWeekly: Int?) -> NSImage {
        let fiveHourReading = reading(geminiFiveHour, font: geminiStatusFont)
        let weeklyReading = reading(geminiWeekly, font: geminiStatusFont)

        let inset: CGFloat = 2
        let iconGap: CGFloat = 5
        let tagGap: CGFloat = 2.5
        let groupGap: CGFloat = 10
        let codexIconWidth: CGFloat = 14
        let antigravityWidth: CGFloat = 16

        let codexReading = showCodex ? reading(codex, font: codexStatusFont) : nil
        let codexRight = codexReading.map { inset + codexIconWidth + iconGap + ceil($0.size().width) }
        let antigravityX = codexRight.map { $0 + groupGap } ?? inset
        let tagX = antigravityX + antigravityWidth + iconGap
        let tagWidth = ceil(max(fiveHourTag.size().width, weeklyTag.size().width))
        let geminiWidth = ceil(max(fiveHourReading.size().width, weeklyReading.size().width))
        let geminiRight = tagX + tagWidth + tagGap + geminiWidth

        let image = NSImage(size: NSSize(width: geminiRight + inset, height: 22), flipped: false) { _ in
            if let codexReading, let codexRight {
                BrandIcons.drawCodex(in: NSRect(x: inset, y: 4, width: codexIconWidth, height: codexIconWidth), color: .black)
                drawCapCenteredRight(codexReading, font: codexStatusFont, right: codexRight, capCenterY: 11)
            }
            BrandIcons.drawAntigravity(in: NSRect(x: antigravityX, y: 4, width: antigravityWidth, height: 14), color: .black)
            drawTaggedReading(tag: fiveHourTag, reading: fiveHourReading, tagX: tagX, right: geminiRight, capCenterY: 16.2)
            drawTaggedReading(tag: weeklyTag, reading: weeklyReading, tagX: tagX, right: geminiRight, capCenterY: 5.8)
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func reading(_ value: Int?, font: NSFont) -> NSAttributedString {
        NSAttributedString(string: value.map { "\($0)%" } ?? "--%", attributes: [
            .font: font,
            .foregroundColor: NSColor.black.withAlphaComponent(value == nil ? 0.55 : 1)
        ])
    }

    private static func drawCapCentered(_ text: NSAttributedString, font: NSFont, x: CGFloat, capCenterY: CGFloat) {
        let size = text.size()
        // In unflipped coordinates, draw(at: y) places the baseline at y + size.height - font.ascender.
        let baselineOffset = size.height - font.ascender
        let y = capCenterY - font.capHeight / 2 - baselineOffset
        text.draw(at: NSPoint(x: x, y: y))
    }

    private static func drawCapCenteredRight(_ text: NSAttributedString, font: NSFont, right: CGFloat, capCenterY: CGFloat) {
        drawCapCentered(text, font: font, x: right - text.size().width, capCenterY: capCenterY)
    }

    private static func drawTaggedReading(tag: NSAttributedString, reading: NSAttributedString,
                                          tagX: CGFloat, right: CGFloat, capCenterY: CGFloat) {
        drawCapCentered(tag, font: geminiTagFont, x: tagX, capCenterY: capCenterY)
        drawCapCenteredRight(reading, font: geminiStatusFont, right: right, capCenterY: capCenterY)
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
