import AppKit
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

    var refreshInterval: TimeInterval { self == .codex ? 60 : 300 }

    func read() throws -> QuotaReading {
        switch self {
        case .codex: try CodexQuota.read()
        case .antigravity: try AntigravityQuota.read()
        }
    }
}

final class QuotaBattery: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: 116)
    private let popover = NSPopover()
    private let details = QuotaDetailsController()
    private var timers: [Timer] = []
    private var dismissalMonitors: [Any] = []
    private var snapshots: [QuotaSource: QuotaSnapshot] = [:]
    private var messages: [QuotaSource: String] = [:]
    private var refreshing: Set<QuotaSource> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let button = statusItem.button else { return }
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
        details.refresh = { [weak self] in self?.refresh() }

        for source in QuotaSource.allCases {
            if let data = UserDefaults.standard.data(forKey: source.cacheKey),
               let snapshot = try? JSONDecoder().decode(QuotaSnapshot.self, from: data) {
                snapshots[source] = snapshot
            }
            messages[source] = cachedMessage(for: source) ?? "正在读取额度…"
            let timer = Timer(timeInterval: source.refreshInterval, repeats: true) { [weak self] _ in
                self?.refresh(source)
            }
            RunLoop.main.add(timer, forMode: .common)
            timers.append(timer)
        }
        show()
        refresh()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake(_:)), name: NSWorkspace.didWakeNotification, object: nil
        )
    }

    private func cachedMessage(for source: QuotaSource) -> String? {
        guard let snapshot = snapshots[source], snapshot.displayableQuota != nil else { return nil }
        let checkedAt = snapshot.checkedAt.formatted(.dateTime.month().day().hour().minute())
        return "上次成功查询于 \(checkedAt)"
    }

    private func show() {
        let sections = QuotaSource.allCases.map { source in
            QuotaSection(title: source.title, windows: snapshots[source]?.displayableQuota?.windows ?? [],
                         message: messages[source])
        }
        if let contentSize = details.show(sections),
           popover.contentSize != contentSize {
            popover.contentSize = contentSize
        }
        guard let button = statusItem.button else { return }
        let codex = snapshots[.codex]?.displayableQuota?.window(minutes: 10_080)
        let gemini = snapshots[.antigravity]?.displayableQuota
        button.image = Self.statusImage(codex: codex?.percent,
                                        geminiFiveHour: gemini?.window(minutes: 300)?.percent,
                                        geminiWeekly: gemini?.window(minutes: 10_080)?.percent)
        let description = sections.map { section in
            let windows = section.windows.map { "\($0.name)剩余 \($0.percent)%" }
            return ([section.title] + windows + [section.message].compactMap { $0 }).joined(separator: " · ")
        }.joined(separator: "\n")
        button.toolTip = description
        button.setAccessibilityLabel(description)
    }

    private func refresh() {
        for source in QuotaSource.allCases { refresh(source) }
    }

    private func refresh(_ source: QuotaSource) {
        guard refreshing.insert(source).inserted else { return }
        details.isRefreshing = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result { try source.read() }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.refreshing.remove(source)
                self.details.isRefreshing = !self.refreshing.isEmpty
                switch result {
                case .success(let reading):
                    self.save(QuotaSnapshot(quota: reading, checkedAt: Date()), for: source)
                    self.messages.removeValue(forKey: source)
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
    }

    @objc private func didWake(_ notification: Notification) {
        refresh()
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
        let quit = NSMenuItem(title: "退出 Codex Quota Battery", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        quit.target = NSApp
        menu.addItem(quit)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY), in: sender)
    }

    func popoverWillShow(_ notification: Notification) {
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

    private static func statusImage(codex: Int?, geminiFiveHour: Int?, geminiWeekly: Int?) -> NSImage {
        let terminal = NSImage(systemSymbolName: "terminal.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .semibold))
        let image = NSImage(size: NSSize(width: 110, height: 22), flipped: false) { _ in
            terminal?.draw(in: NSRect(x: 3, y: 4.5, width: 17, height: 13))
            drawReading(codex, atX: 55, centerY: 11, size: 13)
            drawAntigravityMark(atX: 64, y: 4)
            drawReading(geminiFiveHour, atX: 108, centerY: 16.5, size: 9.7)
            drawReading(geminiWeekly, atX: 108, centerY: 5.5, size: 9.7)
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func drawReading(_ value: Int?, atX right: CGFloat, centerY: CGFloat, size: CGFloat) {
        let reading = NSAttributedString(string: value.map { "\($0)%" } ?? "--%", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold),
            .foregroundColor: NSColor.black.withAlphaComponent(value == nil ? 0.55 : 1)
        ])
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
if arguments.contains("--check-antigravity") {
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
