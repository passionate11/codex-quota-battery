import AppKit
import Darwin

final class QuotaBattery: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private static let snapshotKey = "lastQuotaSnapshot"

    private let statusItem = NSStatusBar.system.statusItem(withLength: 40)
    private let popover = NSPopover()
    private let details = QuotaDetailsController()
    private var timer: Timer?
    private var dismissalMonitors: [Any] = []
    private var snapshot = UserDefaults.standard.data(forKey: QuotaBattery.snapshotKey)
        .flatMap { try? JSONDecoder().decode(QuotaSnapshot.self, from: $0) } {
        didSet {
            if let snapshot, let data = try? JSONEncoder().encode(snapshot) {
                UserDefaults.standard.set(data, forKey: Self.snapshotKey)
            }
        }
    }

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
        let startupMessage = snapshot == nil ? "正在读取 Codex 额度…" : "暂时无法读取 Codex 额度"
        showLastQuota(or: startupMessage)

        refresh()
        timer = Timer.scheduledTimer(timeInterval: 60, target: self,
                                     selector: #selector(refresh), userInfo: nil, repeats: true)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake(_:)), name: NSWorkspace.didWakeNotification, object: nil
        )
    }

    private func showLastQuota(or message: String) {
        guard let snapshot, let quota = snapshot.displayableQuota else {
            show(nil, message: message)
            return
        }
        let checkedAt = snapshot.checkedAt.formatted(.dateTime.month().day().hour().minute())
        show(quota, message: "上次成功查询于 \(checkedAt)")
    }

    private func show(_ quota: CodexQuota?, message: String? = nil) {
        if let contentSize = details.show(quota?.windows ?? [], message: message),
           popover.contentSize != contentSize {
            popover.contentSize = contentSize
        }
        guard let button = statusItem.button else { return }
        button.image = Self.statusImage(percent: quota?.percent)
        let windows = quota?.windows.map { "\($0.name)剩余 \($0.percent)%" }.joined(separator: " · ")
        let description = [windows, message].compactMap { $0 }.joined(separator: " · ")
        button.toolTip = description
        button.setAccessibilityLabel([quota.map { "Codex 剩余 \($0.percent)%" }, message]
            .compactMap { $0 }.joined(separator: " · "))
    }

    @objc private func refresh() {
        guard !details.isRefreshing else { return }
        details.isRefreshing = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result { try CodexQuota.read() }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.details.isRefreshing = false
                switch result {
                case .success(let quota):
                    self.snapshot = QuotaSnapshot(quota: quota, checkedAt: Date())
                    self.show(quota)
                case .failure(let error):
                    if var snapshot = self.snapshot, snapshot.recordFailure() {
                        self.snapshot = snapshot
                    }
                    let message = (error as? QuotaError) == .cliMissing
                        ? "未找到本机 Codex CLI" : "暂时无法读取 Codex 额度"
                    self.showLastQuota(or: message)
                }
            }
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

    private static func statusImage(percent: Int?) -> NSImage {
        let reading = NSMutableAttributedString(string: percent.map { String($0) } ?? "--", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold),
            .foregroundColor: NSColor.black
        ])
        reading.append(NSAttributedString(string: "%", attributes: [
            .font: NSFont.systemFont(ofSize: 9.5, weight: .medium),
            .foregroundColor: NSColor.black.withAlphaComponent(0.84)
        ]))

        let image = NSImage(size: NSSize(width: 32, height: 19), flipped: false) { rect in
            reading.draw(at: NSPoint(x: rect.midX - reading.size().width / 2, y: 4))

            let track = NSRect(x: rect.midX - 12, y: 1.5, width: 24, height: 1.5)
            let radius = track.height / 2
            NSColor.black.withAlphaComponent(0.23).setFill()
            NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius).fill()

            if let percent, percent > 0 {
                var fill = track
                fill.size.width *= CGFloat(percent) / 100
                NSColor.black.withAlphaComponent(0.86).setFill()
                NSBezierPath(roundedRect: fill, xRadius: min(radius, fill.width / 2), yRadius: radius).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

// A stopped helper can close its pipe before the next request is written.
signal(SIGPIPE, SIG_IGN)

if CommandLine.arguments.dropFirst().contains("--check") {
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
