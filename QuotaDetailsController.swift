import AppKit

struct QuotaSection: Equatable {
    let title: String
    let windows: [QuotaWindow]
    let message: String?
}

final class QuotaDetailsController: NSViewController {
    var refresh: (() -> Void)?
    var toggleCodex: ((Bool) -> Void)?
    var isCodexEnabled = false {
        didSet {
            codexSwitch.state = isCodexEnabled ? .on : .off
        }
    }
    var isRefreshing = false {
        didSet {
            refreshButton.isHidden = isRefreshing
            refreshIndicator.isHidden = !isRefreshing
            if isRefreshing {
                refreshIndicator.startAnimation(nil)
            } else {
                refreshIndicator.stopAnimation(nil)
            }
        }
    }

    private let width: CGFloat = 286
    private let margin: CGFloat = 16
    private let body = FlippedView()
    private let refreshButton = NSButton()
    private let refreshIndicator = NSProgressIndicator()
    private let footerDivider = NSBox()
    private let codexLabel = NSTextField(labelWithString: "显示 Codex (GPT)")
    private let codexSwitch = NSSwitch()
    private var displayedSections: [QuotaSection] = []
    private var countdowns: [(resetsAt: Date?, label: NSTextField)] = []
    private var timer: Timer?

    override func loadView() {
        view = FlippedView()

        let title = label("剩余额度", frame: NSRect(x: margin, y: 15, width: 190, height: 22),
                          font: .systemFont(ofSize: 15, weight: .semibold))
        view.addSubview(title)

        let refreshFrame = NSRect(x: width - margin - 28, y: 11, width: 28, height: 28)
        view.addSubview(RefreshBackground(frame: refreshFrame))

        refreshButton.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
        refreshButton.isBordered = false
        refreshButton.contentTintColor = .secondaryLabelColor
        refreshButton.frame = refreshFrame
        refreshButton.target = self
        refreshButton.action = #selector(requestRefresh)
        refreshButton.toolTip = "刷新额度"
        refreshButton.setAccessibilityLabel("刷新额度")
        view.addSubview(refreshButton)

        refreshIndicator.style = .spinning
        refreshIndicator.controlSize = .small
        refreshIndicator.isHidden = true
        refreshIndicator.frame = refreshFrame.insetBy(dx: 6, dy: 6)
        refreshIndicator.setAccessibilityLabel("正在刷新额度")
        view.addSubview(refreshIndicator)
        view.addSubview(body)

        footerDivider.boxType = .separator
        view.addSubview(footerDivider)

        codexLabel.font = .systemFont(ofSize: 12)
        codexLabel.textColor = .secondaryLabelColor
        view.addSubview(codexLabel)

        codexSwitch.controlSize = .mini
        codexSwitch.state = isCodexEnabled ? .on : .off
        codexSwitch.target = self
        codexSwitch.action = #selector(codexSwitchChanged)
        codexSwitch.setAccessibilityLabel("显示 Codex (GPT) 额度")
        view.addSubview(codexSwitch)
    }

    func show(_ sections: [QuotaSection]) -> NSSize? {
        guard sections != displayedSections else { return nil }
        displayedSections = sections
        _ = view
        let contentWidth = width - 2 * margin
        let rowHeight: CGFloat = 61
        body.subviews = []
        countdowns.removeAll(keepingCapacity: true)
        var y: CGFloat = 0
        for (index, section) in sections.enumerated() {
            if index > 0 {
                let divider = NSBox(frame: NSRect(x: 0, y: y + 4, width: contentWidth, height: 1))
                divider.boxType = .separator
                body.addSubview(divider)
                y += 15
            }
            let header = label(section.title, frame: NSRect(x: 0, y: y, width: contentWidth, height: 19),
                               font: .systemFont(ofSize: 12, weight: .semibold))
            header.textColor = .secondaryLabelColor
            body.addSubview(header)
            y += 21
            for window in section.windows {
                addRow(for: window, frame: NSRect(x: 0, y: y, width: contentWidth, height: rowHeight))
                y += rowHeight + 5
            }
            if let message = section.message {
                let status = label(message, frame: NSRect(x: 0, y: y, width: contentWidth, height: 20),
                                   font: .systemFont(ofSize: section.windows.isEmpty ? 13 : 11))
                status.textColor = .secondaryLabelColor
                body.addSubview(status)
                y += 21
            }
        }

        body.frame = NSRect(x: margin, y: 45, width: contentWidth, height: y)

        let dividerY = body.frame.maxY + 6
        footerDivider.frame = NSRect(x: margin, y: dividerY, width: contentWidth, height: 1)

        let switchSize = codexSwitch.fittingSize
        let footerHeight = max(20, ceil(switchSize.height))
        let footerY = dividerY + 10
        codexLabel.frame = NSRect(x: margin, y: footerY + (footerHeight - 17) / 2,
                                  width: contentWidth - switchSize.width - 8, height: 17)
        codexSwitch.frame = NSRect(x: width - margin - switchSize.width,
                                   y: footerY + (footerHeight - switchSize.height) / 2,
                                   width: switchSize.width, height: switchSize.height)

        updateCountdowns()
        return NSSize(width: width, height: footerY + footerHeight + 12)
    }

    private func addRow(for window: QuotaWindow, frame: NSRect) {
        let row = FlippedView(frame: frame)
        let numberWidth: CGFloat = 66
        let name = label(window.name, frame: NSRect(x: 0, y: 4, width: frame.width - numberWidth, height: 21),
                         font: .systemFont(ofSize: 13, weight: .medium))
        let percentFrame = NSRect(x: frame.width - numberWidth, y: 0, width: numberWidth, height: 25)
        let percent = label("\(window.percent)%", frame: percentFrame,
                            font: .monospacedDigitSystemFont(ofSize: 18, weight: .semibold))
        percent.alignment = .right
        percent.setAccessibilityLabel("剩余 \(window.percent)%")

        let progress = QuotaProgressBar(frame: NSRect(x: 0, y: 31, width: frame.width, height: 4),
                                        remaining: window.remaining)
        let clock = NSImageView(frame: NSRect(x: 0, y: 45, width: 12, height: 12))
        clock.image = NSImage(systemSymbolName: "clock", accessibilityDescription: nil)
        clock.contentTintColor = .secondaryLabelColor
        clock.setAccessibilityElement(false)
        let countdown = label("", frame: NSRect(x: 17, y: 42, width: frame.width - 17, height: 19),
                              font: .monospacedDigitSystemFont(ofSize: 12, weight: .regular))
        countdown.textColor = .secondaryLabelColor

        for item in [name, percent, progress, clock, countdown] as [NSView] { row.addSubview(item) }
        body.addSubview(row)
        countdowns.append((window.resetsAt, countdown))
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        updateCountdowns()
        let timer = Timer(timeInterval: 1, target: self, selector: #selector(updateCountdowns), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        timer?.invalidate()
        timer = nil
    }

    @objc private func requestRefresh() {
        refresh?()
    }

    @objc private func codexSwitchChanged() {
        toggleCodex?(codexSwitch.state == .on)
    }

    @objc private func updateCountdowns() {
        let now = Date()
        for (resetsAt, label) in countdowns {
            let text = countdownText(until: resetsAt, now: now)
            if label.stringValue != text { label.stringValue = text }
        }
    }

    private func countdownText(until resetsAt: Date?, now: Date) -> String {
        guard let resetsAt else { return "重置时间未知" }
        let seconds = Int(ceil(resetsAt.timeIntervalSince(now)))
        return switch seconds {
        case 86_400...: "\(seconds / 86_400) 天 \(seconds / 3_600 % 24) 小时后重置"
        case 3_600...: "\(seconds / 3_600) 小时 \(seconds / 60 % 60) 分钟后重置"
        case 60...: "\(seconds / 60) 分钟后重置"
        case 1...: "\(seconds) 秒后重置"
        default: "等待额度刷新"
        }
    }

    private func label(_ text: String, frame: NSRect, font: NSFont) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.frame = frame
        label.font = font
        return label
    }
}

private final class QuotaProgressBar: NSView {
    private let remaining: Double

    init(frame: NSRect, remaining: Double) {
        self.remaining = remaining
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("QuotaProgressBar is created programmatically") }

    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        NSColor.labelColor.withAlphaComponent(0.12).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()

        var fill = bounds
        fill.size.width *= remaining / 100
        if fill.width > 0 {
            let accent = remaining < 20 ? NSColor.systemOrange : NSColor.labelColor.withAlphaComponent(0.55)
            accent.setFill()
            NSBezierPath(roundedRect: fill, xRadius: min(radius, fill.width / 2), yRadius: radius).fill()
        }
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

private final class RefreshBackground: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.055).setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5)).fill()
    }
}
