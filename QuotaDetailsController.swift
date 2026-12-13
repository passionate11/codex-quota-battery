import AppKit

struct QuotaSection: Equatable {
    enum IconKind: Equatable {
        case codex
        case antigravity
    }

    let title: String
    let icon: IconKind
    let windows: [QuotaWindow]
    let weeklyTrend: WeeklyTrendData?
    let statusNote: String?
    let message: String?

    init(title: String, icon: IconKind = .antigravity, windows: [QuotaWindow],
         weeklyTrend: WeeklyTrendData? = nil, statusNote: String? = nil, message: String?) {
        self.title = title
        self.icon = icon
        self.windows = windows
        self.weeklyTrend = weeklyTrend
        self.statusNote = statusNote
        self.message = message
    }
}

final class QuotaDetailsController: NSViewController {
    var refresh: (() -> Void)?
    var toggleCodex: ((Bool) -> Void)?
    var selectTrendRange: ((WeeklyTrendRange) -> Void)?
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

    private static let clockImage = NSImage(systemSymbolName: "clock", accessibilityDescription: nil)
    private static let rightAlignedStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.alignment = .right
        return style
    }()
    private static let percentIntFont = NSFont.monospacedDigitSystemFont(ofSize: 19.5, weight: .semibold)
    private static let percentSymbolFont = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)

    private let width: CGFloat = 316
    private let margin: CGFloat = 14
    private let body = FlippedView()
    private let refreshBackground = RefreshBackground()
    private let refreshButton = HoverIconButton()
    private let refreshIndicator = NSProgressIndicator()
    private let codexIcon = ServiceIconView(frame: .zero, kind: .codex)
    private let codexLabel = NSTextField(labelWithString: "显示 Codex (GPT)")
    private let codexSwitch = NSSwitch()
    private var displayedSections: [QuotaSection] = []
    private var countdowns: [(resetsAt: Date?, label: NSTextField)] = []
    private var timer: Timer?

    override func loadView() {
        view = FlippedView()

        let title = label("剩余额度", frame: NSRect(x: margin + 2, y: 14, width: 200, height: 22),
                          font: .systemFont(ofSize: 15, weight: .semibold))
        view.addSubview(title)

        let refreshFrame = NSRect(x: width - margin - 26, y: 12, width: 26, height: 26)
        refreshBackground.frame = refreshFrame
        view.addSubview(refreshBackground)

        refreshButton.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12.5, weight: .semibold))
        refreshButton.isBordered = false
        refreshButton.contentTintColor = .secondaryLabelColor
        refreshButton.frame = refreshFrame
        refreshButton.target = self
        refreshButton.action = #selector(requestRefresh)
        refreshButton.toolTip = "刷新额度"
        refreshButton.setAccessibilityLabel("刷新额度")
        refreshButton.onHoverChanged = { [weak self] hovered in
            self?.refreshBackground.isHovered = hovered
        }
        refreshButton.isHidden = isRefreshing
        view.addSubview(refreshButton)

        refreshIndicator.style = .spinning
        refreshIndicator.controlSize = .small
        refreshIndicator.isHidden = !isRefreshing
        if isRefreshing {
            refreshIndicator.startAnimation(nil)
        }
        refreshIndicator.frame = refreshFrame.insetBy(dx: 5, dy: 5)
        refreshIndicator.setAccessibilityLabel("正在刷新额度")
        view.addSubview(refreshIndicator)
        view.addSubview(body)

        view.addSubview(codexIcon)

        codexLabel.font = .systemFont(ofSize: 12, weight: .medium)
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
        let cardWidth = width - 2 * margin
        body.subviews = []
        countdowns.removeAll(keepingCapacity: true)

        var y: CGFloat = 0
        for (index, section) in sections.enumerated() {
            if index > 0 { y += 10 }
            let card = buildSectionCard(section, width: cardWidth)
            card.frame.origin = NSPoint(x: 0, y: y)
            body.addSubview(card)
            y += card.frame.height
        }

        body.frame = NSRect(x: margin, y: 46, width: cardWidth, height: y)

        let switchSize = codexSwitch.fittingSize
        let footerHeight = max(20, ceil(switchSize.height))
        let footerY = body.frame.maxY + 11
        codexIcon.frame = NSRect(x: margin + 3, y: footerY + (footerHeight - 13) / 2, width: 13, height: 13)
        codexLabel.frame = NSRect(x: margin + 22, y: footerY + (footerHeight - 17) / 2,
                                  width: cardWidth - switchSize.width - 28, height: 17)
        codexSwitch.frame = NSRect(x: width - margin - 2 - switchSize.width,
                                   y: footerY + (footerHeight - switchSize.height) / 2,
                                   width: switchSize.width, height: switchSize.height)

        updateCountdowns()
        return NSSize(width: width, height: footerY + footerHeight + 12)
    }

    private func buildSectionCard(_ section: QuotaSection, width: CGFloat) -> NSView {
        let padX: CGFloat = 13
        let padTop: CGFloat = 11
        let padBottom: CGFloat = 12
        let innerW = width - padX * 2
        let card = SectionCardView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        var y: CGFloat = padTop

        // Header: service icon + title on left, subtle sync note on right
        let iconView = ServiceIconView(frame: NSRect(x: padX, y: y + 2.5, width: 13, height: 13), kind: section.icon)
        card.addSubview(iconView)

        let noteWidth: CGFloat = section.statusNote == nil ? 0 : 96
        let header = label(section.title,
                           frame: NSRect(x: padX + 18, y: y, width: innerW - 18 - noteWidth, height: 18),
                           font: .systemFont(ofSize: 12, weight: .semibold))
        header.textColor = .secondaryLabelColor
        card.addSubview(header)

        if let note = section.statusNote {
            let noteLabel = label(note,
                                  frame: NSRect(x: padX + innerW - noteWidth, y: y + 1, width: noteWidth, height: 16),
                                  font: .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular))
            noteLabel.alignment = .right
            noteLabel.textColor = .tertiaryLabelColor
            card.addSubview(noteLabel)
        }
        y += 24

        let rowHeight: CGFloat = 58
        for (idx, window) in section.windows.enumerated() {
            if idx > 0 { y += 6 }
            let pacingRemaining = (window.windowDurationMins == 10_080)
                ? Self.linearPacingRemaining(resetsAt: window.resetsAt, now: section.weeklyTrend?.now ?? Date())
                : nil
            let row = buildQuotaRow(for: window, pacingRemaining: pacingRemaining,
                                    frame: NSRect(x: padX, y: y, width: innerW, height: rowHeight))
            card.addSubview(row)
            y += rowHeight
        }

        if let trend = section.weeklyTrend {
            let trendHeight: CGFloat = 110
            let trendView = WeeklyTrendView(frame: NSRect(x: padX, y: y + 6, width: innerW, height: trendHeight),
                                            data: trend,
                                            onSelectRange: { [weak self] range in self?.selectTrendRange?(range) })
            card.addSubview(trendView)
            y += trendHeight + 6
        }

        if let message = section.message {
            let status = label(message, frame: NSRect(x: padX, y: y + 2, width: innerW, height: 20),
                               font: .systemFont(ofSize: 12.5, weight: .regular))
            status.textColor = .secondaryLabelColor
            card.addSubview(status)
            y += 22
        }

        card.frame.size.height = y + padBottom
        return card
    }

    private func buildQuotaRow(for window: QuotaWindow, pacingRemaining: Double?, frame: NSRect) -> NSView {
        let row = FlippedView(frame: frame)
        let numberWidth: CGFloat = 78
        let name = label(window.name, frame: NSRect(x: 0, y: 5, width: frame.width - numberWidth, height: 20),
                         font: .systemFont(ofSize: 13, weight: .medium))
        let percentFrame = NSRect(x: frame.width - numberWidth, y: 0, width: numberWidth, height: 25)
        let percent = NSTextField(labelWithAttributedString: Self.formattedPercent(window.percent, isLow: window.remaining < 20))
        percent.frame = percentFrame
        percent.alignment = .right
        percent.setAccessibilityLabel("剩余 \(window.percent)%")

        let progress = QuotaProgressBar(frame: NSRect(x: 0, y: 29, width: frame.width, height: 10),
                                        remaining: window.remaining,
                                        pacingRemaining: pacingRemaining)

        let clock = NSImageView(frame: NSRect(x: 0, y: 44, width: 11.5, height: 11.5))
        clock.image = Self.clockImage
        clock.contentTintColor = .secondaryLabelColor
        clock.setAccessibilityElement(false)
        let paceWidth: CGFloat = pacingRemaining == nil ? 0 : 88
        let countdown = label("", frame: NSRect(x: 16, y: 41.5, width: frame.width - 16 - paceWidth, height: 17),
                              font: .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular))
        countdown.textColor = .secondaryLabelColor

        for item in [name, percent, progress, clock, countdown] as [NSView] { row.addSubview(item) }
        if let pacingRemaining {
            let paceText = "匀速应剩 \(Int(pacingRemaining.rounded()))%"
            let paceLabel = label(paceText,
                                  frame: NSRect(x: frame.width - paceWidth, y: 42, width: paceWidth, height: 16),
                                  font: .monospacedDigitSystemFont(ofSize: 11, weight: .medium))
            paceLabel.alignment = .right
            paceLabel.textColor = .tertiaryLabelColor
            row.addSubview(paceLabel)
        }
        countdowns.append((window.resetsAt, countdown))
        return row
    }

    private static func formattedPercent(_ value: Int, isLow: Bool) -> NSAttributedString {
        let result = NSMutableAttributedString(string: "\(value)", attributes: [
            .font: percentIntFont,
            .foregroundColor: isLow ? NSColor.systemOrange : NSColor.labelColor,
            .paragraphStyle: rightAlignedStyle
        ])
        result.append(NSAttributedString(string: "%", attributes: [
            .font: percentSymbolFont,
            .foregroundColor: isLow ? NSColor.systemOrange.withAlphaComponent(0.85) : NSColor.secondaryLabelColor,
            .paragraphStyle: rightAlignedStyle
        ]))
        return result
    }

    private static func linearPacingRemaining(resetsAt: Date?, now: Date) -> Double? {
        guard let resetsAt, resetsAt > now else { return nil }
        let cycle: TimeInterval = 7 * 86_400
        let remainingFraction = min(1, max(0, resetsAt.timeIntervalSince(now) / cycle))
        return remainingFraction * 100
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        updateCountdowns()
        let timer = Timer(timeInterval: 1, target: self, selector: #selector(updateCountdowns), userInfo: nil, repeats: true)
        timer.tolerance = 0.25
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
    private let pacingRemaining: Double?

    init(frame: NSRect, remaining: Double, pacingRemaining: Double? = nil) {
        self.remaining = remaining
        self.pacingRemaining = pacingRemaining
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("QuotaProgressBar is created programmatically") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let barHeight: CGFloat = 6
        let barRect = NSRect(x: 0, y: (bounds.height - barHeight) / 2, width: bounds.width, height: barHeight)
        let radius = barHeight / 2

        let trackColor = isDark
            ? NSColor.white.withAlphaComponent(0.11)
            : NSColor.black.withAlphaComponent(0.10)
        trackColor.setFill()
        let trackPath = NSBezierPath(roundedRect: barRect, xRadius: radius, yRadius: radius)
        trackPath.fill()

        var fill = barRect
        fill.size.width *= min(1, max(0, remaining / 100))
        if fill.width > 0 {
            let fillPath = NSBezierPath(roundedRect: fill, xRadius: min(radius, fill.width / 2), yRadius: radius)
            let isLow = remaining < 20
            let topColor: NSColor
            let botColor: NSColor
            if isLow {
                topColor = NSColor.systemOrange.withAlphaComponent(0.95)
                botColor = NSColor.systemOrange.withAlphaComponent(0.78)
            } else if isDark {
                topColor = NSColor.white.withAlphaComponent(0.84)
                botColor = NSColor.white.withAlphaComponent(0.68)
            } else {
                topColor = NSColor.black.withAlphaComponent(0.76)
                botColor = NSColor.black.withAlphaComponent(0.60)
            }
            NSGraphicsContext.saveGraphicsState()
            fillPath.addClip()
            if let gradient = NSGradient(starting: topColor, ending: botColor) {
                gradient.draw(in: fill, angle: 90)
            } else {
                topColor.setFill()
                fill.fill()
            }
            NSGraphicsContext.restoreGraphicsState()
        }

        // Subtle linear 7-day pacing marker notch on the weekly bar
        if let pacing = pacingRemaining, pacing > 2, pacing < 98 {
            let tickX = barRect.minX + barRect.width * CGFloat(pacing / 100)
            let tickRect = NSRect(x: tickX - 1, y: barRect.minY - 2, width: 2, height: barHeight + 4)
            let tickPath = NSBezierPath(roundedRect: tickRect, xRadius: 1, yRadius: 1)
            let onFilled = pacing <= remaining
            let tickColor: NSColor
            if isDark {
                tickColor = onFilled
                    ? NSColor(calibratedWhite: 0.14, alpha: 0.92)
                    : NSColor.white.withAlphaComponent(0.68)
            } else {
                tickColor = onFilled
                    ? NSColor.white.withAlphaComponent(0.95)
                    : NSColor.black.withAlphaComponent(0.55)
            }
            tickColor.setFill()
            tickPath.fill()
        }
    }
}

private final class SectionCardView: NSView {
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 11, yRadius: 11)
        let fill = isDark
            ? NSColor.white.withAlphaComponent(0.055)
            : NSColor.white.withAlphaComponent(0.42)
        fill.setFill()
        path.fill()

        let stroke = isDark
            ? NSColor.white.withAlphaComponent(0.10)
            : NSColor.black.withAlphaComponent(0.07)
        stroke.setStroke()
        path.lineWidth = 0.6
        path.stroke()
    }
}

private final class ServiceIconView: NSView {
    private let kind: QuotaSection.IconKind

    init(frame: NSRect, kind: QuotaSection.IconKind) {
        self.kind = kind
        super.init(frame: frame)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("ServiceIconView is created programmatically") }

    override func draw(_ dirtyRect: NSRect) {
        switch kind {
        case .antigravity:
            BrandIcons.drawAntigravity(in: bounds, color: .secondaryLabelColor)
        case .codex:
            BrandIcons.drawCodex(in: bounds, color: .secondaryLabelColor)
        }
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

private final class RefreshBackground: NSView {
    var isHovered = false {
        didSet {
            guard isHovered != oldValue else { return }
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let alpha: CGFloat = isHovered ? 0.11 : 0.055
        NSColor.labelColor.withAlphaComponent(alpha).setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5)).fill()
    }
}

private final class HoverIconButton: NSButton {
    var onHoverChanged: ((Bool) -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds,
                                       options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
    }
}

private final class WeeklyTrendView: NSView {
    private let titleLabel = NSTextField(labelWithString: "周水位")
    private let rangeToggle: RangeToggleView
    private let summaryLabel = NSTextField(labelWithString: "")
    private let canvas: WeeklyBatteryCanvas
    private let model: WeeklyBatteryModel

    init(frame: NSRect, data: WeeklyTrendData, onSelectRange: @escaping (WeeklyTrendRange) -> Void) {
        self.model = WeeklyBatteryModel(data: data)
        self.rangeToggle = RangeToggleView(frame: NSRect(x: 44, y: 9, width: 60, height: 19),
                                           selected: data.range,
                                           onSelect: onSelectRange)
        self.canvas = WeeklyBatteryCanvas(frame: NSRect(x: 0, y: 35, width: frame.width, height: 75), model: model)
        super.init(frame: frame)

        titleLabel.frame = NSRect(x: 0, y: 10.5, width: 42, height: 17)
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = .labelColor
        addSubview(titleLabel)

        addSubview(rangeToggle)

        summaryLabel.frame = NSRect(x: 108, y: 10.5, width: frame.width - 108, height: 17)
        summaryLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        summaryLabel.alignment = .right
        summaryLabel.lineBreakMode = .byTruncatingHead
        addSubview(summaryLabel)

        addSubview(canvas)
        applyDefaultHeader()

        canvas.onHover = { [weak self] cell in
            guard let self else { return }
            if let cell {
                self.applyHoverHeader(cell)
            } else {
                self.applyDefaultHeader()
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("WeeklyTrendView is created programmatically") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.10).setFill()
        NSRect(x: 0, y: 1, width: bounds.width, height: 0.75).fill()
    }

    private func applyDefaultHeader() {
        summaryLabel.stringValue = model.summaryText
        summaryLabel.textColor = model.isWarning ? .systemOrange : .secondaryLabelColor
    }

    private func applyHoverHeader(_ cell: WeeklyBatteryCell) {
        switch cell.state {
        case let .recorded(remaining, drop):
            var text = "\(cell.hoverLabel) · 剩 \(Self.formatPercent(remaining))%"
            if let drop, drop >= 0.05 {
                let dropStr = drop < 1 ? String(format: "%.1f", drop) : "\(Int(drop.rounded()))"
                text += " (-\(dropStr)%)"
            }
            summaryLabel.stringValue = text
            summaryLabel.textColor = remaining < 20 ? .systemOrange : .labelColor
        case .unrecorded:
            if let expected = cell.expectedRemaining {
                summaryLabel.stringValue = "\(cell.hoverLabel) · 匀速应剩 \(Int(expected.rounded()))%"
            } else {
                summaryLabel.stringValue = "\(cell.hoverLabel) · 暂无记录"
            }
            summaryLabel.textColor = .secondaryLabelColor
        case .future:
            if let expected = cell.expectedRemaining {
                summaryLabel.stringValue = "\(cell.hoverLabel) · 匀速应剩 \(Int(expected.rounded()))%"
            } else {
                summaryLabel.stringValue = "\(cell.hoverLabel) · 未到"
            }
            summaryLabel.textColor = .secondaryLabelColor
        }
    }

    private static func formatPercent(_ value: Double) -> String {
        let clamped = min(100, max(0, value))
        let rounded = (clamped * 10).rounded() / 10
        if abs(rounded - rounded.rounded()) < 0.05 {
            return "\(Int(rounded.rounded()))"
        }
        return String(format: "%.1f", rounded)
    }
}

private final class RangeToggleView: NSView {
    private static let centeredStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        return style
    }()
    private static let activeFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
    private static let inactiveFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .medium)

    private var selected: WeeklyTrendRange
    private let onSelect: (WeeklyTrendRange) -> Void

    init(frame: NSRect, selected: WeeklyTrendRange, onSelect: @escaping (WeeklyTrendRange) -> Void) {
        self.selected = selected
        self.onSelect = onSelect
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel("切换 24 小时或 7 天水位视图")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("RangeToggleView is created programmatically") }

    override var isFlipped: Bool { true }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        guard bounds.contains(pt) else { return }
        let chosen: WeeklyTrendRange = pt.x < bounds.midX ? .day : .week
        guard chosen != selected else { return }
        selected = chosen
        needsDisplay = true
        onSelect(chosen)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        let trackFill = isDark
            ? NSColor.white.withAlphaComponent(0.09)
            : NSColor.black.withAlphaComponent(0.08)
        trackFill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 5.5, yRadius: 5.5).fill()

        let halfW = bounds.width / 2
        let inset: CGFloat = 1.5
        let activeX: CGFloat = selected == .day ? inset : halfW + 0.5
        let activeW: CGFloat = halfW - inset - 0.5
        let activeRect = NSRect(x: activeX, y: inset, width: activeW, height: bounds.height - inset * 2)

        let activePath = NSBezierPath(roundedRect: activeRect, xRadius: 4, yRadius: 4)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(isDark ? 0.35 : 0.14)
        shadow.shadowBlurRadius = 2.0
        shadow.shadowOffset = NSSize(width: 0, height: -0.5)
        shadow.set()

        let activeFill = isDark
            ? NSColor.white.withAlphaComponent(0.24)
            : NSColor.white.withAlphaComponent(0.84)
        activeFill.setFill()
        activePath.fill()
        NSGraphicsContext.restoreGraphicsState()

        if !isDark {
            NSColor.black.withAlphaComponent(0.06).setStroke()
            activePath.lineWidth = 0.5
            activePath.stroke()
        }

        drawOption("24h", in: NSRect(x: 0, y: 0, width: halfW, height: bounds.height), active: selected == .day)
        drawOption("7天", in: NSRect(x: halfW, y: 0, width: halfW, height: bounds.height), active: selected == .week)
    }

    private func drawOption(_ title: String, in rect: NSRect, active: Bool) {
        let font = active ? Self.activeFont : Self.inactiveFont
        let color: NSColor = active ? .labelColor : .secondaryLabelColor
        let attr = NSAttributedString(string: title, attributes: [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: Self.centeredStyle
        ])
        let sz = attr.size()
        attr.draw(in: NSRect(x: rect.minX, y: rect.minY + (rect.height - sz.height) / 2 - 0.5,
                             width: rect.width, height: sz.height))
    }
}

private struct WeeklyBatteryCell {
    enum State {
        case recorded(remaining: Double, drop: Double?)
        case unrecorded
        case future
    }

    let axisLabel: String
    let hoverLabel: String
    let isCurrent: Bool
    let expectedRemaining: Double?
    let state: State
}

private struct WeeklyBatteryModel {
    static let cycleDuration: TimeInterval = 7 * 86_400
    private static let shortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "M/d"
        return f
    }()

    let cells: [WeeklyBatteryCell]
    let cellGap: CGFloat
    let summaryText: String
    let isWarning: Bool

    init(data: WeeklyTrendData) {
        let now = data.now
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: now)

        let windowStart: Date
        let windowEnd: Date
        let hasPacing: Bool
        if let resetsAt = data.resetsAt, resetsAt > now.addingTimeInterval(-3_600) {
            windowEnd = resetsAt
            windowStart = resetsAt.addingTimeInterval(-Self.cycleDuration)
            hasPacing = true
        } else {
            windowEnd = now
            windowStart = now.addingTimeInterval(-Self.cycleDuration)
            hasPacing = false
        }

        // Filter points to the active 7-day cycle
        let minTs = windowStart.addingTimeInterval(-60)
        let maxTs = max(now, windowEnd).addingTimeInterval(60)
        var filtered = data.points.filter { point in
            guard point.timestamp >= minTs, point.timestamp <= maxTs else { return false }
            if let currentReset = data.resetsAt, let pointReset = point.resetsAt,
               abs(pointReset.timeIntervalSince(currentReset)) > 21_600 {
                return false
            }
            return true
        }
        if filtered.count >= 2 {
            var isSorted = true
            for i in 1..<filtered.count where filtered[i].timestamp < filtered[i - 1].timestamp {
                isSorted = false
                break
            }
            if !isSorted {
                filtered.sort { $0.timestamp < $1.timestamp }
            }
        }

        // Trim any pre-reset samples if a > +25% reset jump occurred
        if filtered.count >= 2 {
            var cutIndex = 0
            for i in 1..<filtered.count {
                if filtered[i].remaining - filtered[i - 1].remaining > 25 {
                    cutIndex = i
                }
            }
            if cutIndex > 0 {
                filtered = Array(filtered[cutIndex...])
            }
        }

        let expectedAt: (Date) -> Double? = { date in
            guard hasPacing else { return nil }
            let remainingFrac = windowEnd.timeIntervalSince(date) / Self.cycleDuration
            return min(100, max(0, remainingFrac * 100))
        }

        let builtCells: [WeeklyBatteryCell]
        let deltaLabelPrefix: String
        let periodDrop: Double?
        let hasBaselineBeforePeriod: Bool

        switch data.range {
        case .week:
            self.cellGap = 6
            deltaLabelPrefix = "今日"

            let firstDay: Date
            if hasPacing {
                let cycleStartDay = calendar.startOfDay(for: windowStart)
                let dayOffset = calendar.dateComponents([.day], from: cycleStartDay, to: todayStart).day ?? 0
                if dayOffset >= 0 && dayOffset <= 6 {
                    firstDay = cycleStartDay
                } else {
                    firstDay = calendar.date(byAdding: .day, value: -6, to: todayStart) ?? todayStart
                }
            } else {
                firstDay = calendar.date(byAdding: .day, value: -6, to: todayStart) ?? todayStart
            }

            var pointsByDay: [Date: [WeeklyQuotaPoint]] = [:]
            for point in filtered {
                let day = calendar.startOfDay(for: point.timestamp)
                pointsByDay[day, default: []].append(point)
            }

            var result: [WeeklyBatteryCell] = []
            var previousRemaining: Double? = filtered.last { $0.timestamp < firstDay }?.remaining

            for offset in 0..<7 {
                let dayStart = calendar.date(byAdding: .day, value: offset, to: firstDay) ?? todayStart
                let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86_400)
                let shortDate = Self.shortDateFormatter.string(from: dayStart)
                let isToday = calendar.isDate(dayStart, inSameDayAs: todayStart)
                let axisLabel = isToday ? "今天" : shortDate
                let hoverLabel = isToday ? "今天" : shortDate
                let refTime = isToday ? now : min(dayEnd, windowEnd)
                let expected = expectedAt(refTime)

                if dayStart > todayStart {
                    result.append(WeeklyBatteryCell(axisLabel: axisLabel, hoverLabel: hoverLabel,
                                                    isCurrent: false, expectedRemaining: expected, state: .future))
                    continue
                }

                if isToday {
                    let todayPoints = pointsByDay[dayStart] ?? []
                    let baseline = previousRemaining ?? (todayPoints.count >= 2 ? todayPoints.first?.remaining : nil)
                    let drop = baseline.map { max(0, $0 - data.currentRemaining) }
                    result.append(WeeklyBatteryCell(axisLabel: axisLabel, hoverLabel: hoverLabel,
                                                    isCurrent: true, expectedRemaining: expected,
                                                    state: .recorded(remaining: data.currentRemaining, drop: drop)))
                    previousRemaining = data.currentRemaining
                } else if let dayPoints = pointsByDay[dayStart], let last = dayPoints.last {
                    let baseline = previousRemaining ?? (dayPoints.count >= 2 ? dayPoints.first?.remaining : nil)
                    let drop = baseline.map { max(0, $0 - last.remaining) }
                    result.append(WeeklyBatteryCell(axisLabel: axisLabel, hoverLabel: hoverLabel,
                                                    isCurrent: false, expectedRemaining: expected,
                                                    state: .recorded(remaining: last.remaining, drop: drop)))
                    previousRemaining = last.remaining
                } else if let carried = previousRemaining {
                    result.append(WeeklyBatteryCell(axisLabel: axisLabel, hoverLabel: hoverLabel,
                                                    isCurrent: false, expectedRemaining: expected,
                                                    state: .recorded(remaining: carried, drop: 0)))
                } else {
                    result.append(WeeklyBatteryCell(axisLabel: axisLabel, hoverLabel: hoverLabel,
                                                    isCurrent: false, expectedRemaining: expected, state: .unrecorded))
                }
            }
            builtCells = result
            hasBaselineBeforePeriod = filtered.first.map { $0.timestamp <= todayStart } ?? false
            if let todayCell = result.first(where: { $0.isCurrent }),
               case let .recorded(_, drop) = todayCell.state {
                periodDrop = drop
            } else {
                periodDrop = nil
            }

        case .day:
            self.cellGap = 5
            deltaLabelPrefix = "近24h"

            // 8 clock-aligned 3-hour buckets ending at the current 3-hour slot
            let currentHour = calendar.component(.hour, from: now)
            let slotHour = (currentHour / 3) * 3
            let currentSlotStart = calendar.date(bySettingHour: slotHour, minute: 0, second: 0, of: now) ?? now
            let slotSeconds: TimeInterval = 3 * 3_600
            let firstSlotStart = currentSlotStart.addingTimeInterval(-7 * slotSeconds)
            let totalWindowEnd = firstSlotStart.addingTimeInterval(8 * slotSeconds)

            var buckets = Array(repeating: [WeeklyQuotaPoint](), count: 8)
            var baselineBefore24h: WeeklyQuotaPoint?
            var earliestIn24h: WeeklyQuotaPoint?
            for point in filtered {
                if point.timestamp < firstSlotStart {
                    baselineBefore24h = point
                } else if point.timestamp < totalWindowEnd {
                    if earliestIn24h == nil { earliestIn24h = point }
                    let idx = Int(point.timestamp.timeIntervalSince(firstSlotStart) / slotSeconds)
                    if idx >= 0 && idx < 8 {
                        buckets[idx].append(point)
                    }
                }
            }

            var result: [WeeklyBatteryCell] = []
            result.reserveCapacity(8)
            var previousRemaining: Double? = baselineBefore24h?.remaining

            for idx in 0..<8 {
                let slotStart = firstSlotStart.addingTimeInterval(TimeInterval(idx) * slotSeconds)
                let slotEnd = slotStart.addingTimeInterval(slotSeconds)
                let isCurrent = idx == 7
                let hour = calendar.component(.hour, from: slotStart)
                let nextHour = (hour + 3) % 24
                let axisLabel = isCurrent ? "现在" : String(format: "%02d", hour)
                let hoverLabel = isCurrent
                    ? String(format: "%02d时–现在", hour)
                    : String(format: "%02d–%02d时", hour, nextHour)
                let expected = expectedAt(isCurrent ? now : slotEnd)

                let slotPoints = buckets[idx]

                if isCurrent {
                    let baseline = previousRemaining ?? (slotPoints.count >= 2 ? slotPoints.first?.remaining : nil)
                    let drop = baseline.map { max(0, $0 - data.currentRemaining) }
                    result.append(WeeklyBatteryCell(axisLabel: axisLabel, hoverLabel: hoverLabel,
                                                    isCurrent: true, expectedRemaining: expected,
                                                    state: .recorded(remaining: data.currentRemaining, drop: drop)))
                    previousRemaining = data.currentRemaining
                } else if let last = slotPoints.last {
                    let baseline = previousRemaining ?? (slotPoints.count >= 2 ? slotPoints.first?.remaining : nil)
                    let drop = baseline.map { max(0, $0 - last.remaining) }
                    result.append(WeeklyBatteryCell(axisLabel: axisLabel, hoverLabel: hoverLabel,
                                                    isCurrent: false, expectedRemaining: expected,
                                                    state: .recorded(remaining: last.remaining, drop: drop)))
                    previousRemaining = last.remaining
                } else if let carried = previousRemaining {
                    result.append(WeeklyBatteryCell(axisLabel: axisLabel, hoverLabel: hoverLabel,
                                                    isCurrent: false, expectedRemaining: expected,
                                                    state: .recorded(remaining: carried, drop: 0)))
                } else {
                    result.append(WeeklyBatteryCell(axisLabel: axisLabel, hoverLabel: hoverLabel,
                                                    isCurrent: false, expectedRemaining: expected, state: .unrecorded))
                }
            }
            builtCells = result
            hasBaselineBeforePeriod = baselineBefore24h != nil
            let periodBaseline = baselineBefore24h?.remaining ?? (filtered.count >= 2 ? earliestIn24h?.remaining : nil)
            periodDrop = periodBaseline.map { max(0, $0 - data.currentRemaining) }
        }

        self.cells = builtCells

        // Concise top-right summary: period drop + pacing vs even 7-day burn
        var warning = data.currentRemaining < 20
        var parts: [String] = []

        if let drop = periodDrop {
            if drop >= 0.05 {
                let formatted = drop < 1 ? String(format: "%.1f", drop) : "\(Int(drop.rounded()))"
                parts.append("\(deltaLabelPrefix) -\(formatted)%")
            } else if hasBaselineBeforePeriod {
                parts.append("\(deltaLabelPrefix) 0%")
            }
        }

        if hasPacing {
            let elapsed = min(1, max(0, now.timeIntervalSince(windowStart) / Self.cycleDuration))
            let expectedRemaining = (1 - elapsed) * 100
            let margin = data.currentRemaining - expectedRemaining
            if elapsed < 0.02 && data.currentRemaining >= 95 {
                parts.append("新周期")
            } else if margin >= 5 {
                parts.append("省 \(Int(margin.rounded()))%")
            } else if margin <= -5 {
                parts.append("偏快 \(Int((-margin).rounded()))%")
                if margin <= -10 { warning = true }
            } else {
                parts.append("接近匀速")
            }
        }

        self.summaryText = parts.isEmpty ? "自动记录中" : parts.joined(separator: " · ")
        self.isWarning = warning
    }
}

private final class WeeklyBatteryCanvas: NSView {
    private static let centeredStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        return style
    }()
    private static let digitFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .bold)
    private static let dashFont = NSFont.systemFont(ofSize: 11, weight: .medium)
    private static let axisBoldFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .bold)
    private static let axisRegularFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)

    var onHover: ((WeeklyBatteryCell?) -> Void)?

    private let model: WeeklyBatteryModel
    private let cellHeight: CGFloat = 54
    private var hoveredIndex: Int? {
        didSet {
            guard hoveredIndex != oldValue else { return }
            needsDisplay = true
            onHover?(hoveredIndex.map { model.cells[$0] })
        }
    }

    init(frame: NSRect, model: WeeklyBatteryModel) {
        self.model = model
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("WeeklyBatteryCanvas is created programmatically") }

    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                  owner: self,
                                  userInfo: nil)
        addTrackingArea(area)
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        updateHover(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        hoveredIndex = nil
    }

    private func cellRect(at index: Int) -> NSRect {
        let count = CGFloat(max(1, model.cells.count))
        let gap = model.cellGap
        let cellW = (bounds.width - gap * (count - 1)) / count
        return NSRect(x: CGFloat(index) * (cellW + gap), y: 2, width: cellW, height: cellHeight)
    }

    private func updateHover(at point: NSPoint) {
        for index in model.cells.indices {
            let rect = cellRect(at: index).insetBy(dx: -model.cellGap / 2, dy: -2)
            if rect.contains(point) {
                hoveredIndex = index
                return
            }
        }
        hoveredIndex = nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        for (index, cell) in model.cells.enumerated() {
            let box = cellRect(at: index)
            let isHovered = hoveredIndex == index
            let path = NSBezierPath(roundedRect: box, xRadius: 7, yRadius: 7)

            switch cell.state {
            case let .recorded(remaining, drop):
                let isLow = remaining < 20
                let hadBurn = (drop ?? 0) >= 0.05
                let shellFill: NSColor = if isDark {
                    NSColor.white.withAlphaComponent(cell.isCurrent ? 0.14 : (isHovered ? 0.14 : 0.08))
                } else {
                    NSColor.white.withAlphaComponent(cell.isCurrent ? 0.46 : (isHovered ? 0.44 : 0.30))
                }
                shellFill.setFill()
                path.fill()

                let waterTop: NSColor
                let waterBottom: NSColor
                if isLow {
                    let topAlpha: CGFloat = cell.isCurrent ? 0.94 : (hadBurn ? 0.72 : 0.56)
                    let botAlpha: CGFloat = cell.isCurrent ? 0.80 : (hadBurn ? 0.60 : 0.46)
                    waterTop = NSColor.systemOrange.withAlphaComponent(topAlpha)
                    waterBottom = NSColor.systemOrange.withAlphaComponent(botAlpha)
                } else if isDark {
                    let topAlpha: CGFloat = cell.isCurrent ? 0.90 : (hadBurn ? 0.52 : 0.36)
                    let botAlpha: CGFloat = cell.isCurrent ? 0.76 : (hadBurn ? 0.40 : 0.28)
                    waterTop = NSColor.white.withAlphaComponent(topAlpha)
                    waterBottom = NSColor.white.withAlphaComponent(botAlpha)
                } else {
                    let topAlpha: CGFloat = cell.isCurrent ? 0.84 : (hadBurn ? 0.54 : 0.36)
                    let botAlpha: CGFloat = cell.isCurrent ? 0.72 : (hadBurn ? 0.44 : 0.28)
                    waterTop = NSColor.black.withAlphaComponent(topAlpha)
                    waterBottom = NSColor.black.withAlphaComponent(botAlpha)
                }

                let clamped = min(100, max(0, remaining))
                let fillH = clamped > 0 ? max(5, box.height * CGFloat(clamped / 100)) : 0
                if fillH > 0 {
                    let fillRect = NSRect(x: box.minX, y: box.maxY - fillH, width: box.width, height: fillH)
                    NSGraphicsContext.saveGraphicsState()
                    path.addClip()
                    if let gradient = NSGradient(starting: waterTop, ending: waterBottom) {
                        gradient.draw(in: fillRect, angle: 90)
                    } else {
                        waterTop.setFill()
                        fillRect.fill()
                    }
                    // Crisp subtle waterline sheen when partially filled
                    if clamped < 97 && fillH >= 6 {
                        let sheen = isDark
                            ? NSColor.white.withAlphaComponent(cell.isCurrent ? 0.35 : 0.22)
                            : NSColor.white.withAlphaComponent(cell.isCurrent ? 0.22 : 0.30)
                        sheen.setFill()
                        NSRect(x: fillRect.minX, y: fillRect.minY, width: fillRect.width, height: 1.0).fill()
                    }
                    NSGraphicsContext.restoreGraphicsState()
                }

                let borderColor: NSColor
                let borderWidth: CGFloat
                if cell.isCurrent || isHovered {
                    borderColor = if isLow {
                        NSColor.systemOrange
                    } else if isDark {
                        NSColor.white.withAlphaComponent(cell.isCurrent ? 0.90 : 0.52)
                    } else {
                        NSColor.black.withAlphaComponent(cell.isCurrent ? 0.84 : 0.46)
                    }
                    borderWidth = cell.isCurrent ? 1.25 : 1.0
                } else {
                    borderColor = NSColor.labelColor.withAlphaComponent(0.11)
                    borderWidth = 0.6
                }
                borderColor.setStroke()
                let borderPath = NSBezierPath(roundedRect: box.insetBy(dx: 0.6, dy: 0.6), xRadius: 6.4, yRadius: 6.4)
                borderPath.lineWidth = borderWidth
                borderPath.stroke()

                // High-contrast percentage number inside cell
                let insideFill = fillH >= 20
                let numColor: NSColor
                if insideFill {
                    if isLow {
                        numColor = NSColor.white.withAlphaComponent(0.96)
                    } else if isDark {
                        numColor = cell.isCurrent
                            ? NSColor(calibratedWhite: 0.08, alpha: 0.95)
                            : NSColor.white.withAlphaComponent(0.95)
                    } else {
                        numColor = NSColor.white.withAlphaComponent(0.96)
                    }
                } else {
                    numColor = isLow ? .systemOrange : .labelColor
                }

                let numY: CGFloat = insideFill ? (box.maxY - 17.5) : (box.minY + (box.height - fillH - 13) / 2)
                let numRect = NSRect(x: box.minX, y: numY, width: box.width, height: 14)

                // Proportional even-pace reference line inside the cell (avoiding digits)
                if let expected = cell.expectedRemaining {
                    drawExpectedLine(expected, in: box, clipPath: path, isDark: isDark,
                                     isCurrent: cell.isCurrent, actualRemaining: clamped, avoidRect: numRect)
                }

                drawCenteredText("\(Int(clamped.rounded()))",
                                 in: numRect,
                                 font: Self.digitFont,
                                 color: numColor)

            case .unrecorded:
                let fill = isDark
                    ? NSColor.white.withAlphaComponent(isHovered ? 0.09 : 0.05)
                    : NSColor.black.withAlphaComponent(isHovered ? 0.09 : 0.055)
                fill.setFill()
                path.fill()
                if let expected = cell.expectedRemaining {
                    drawExpectedLine(expected, in: box, clipPath: path, isDark: isDark,
                                     isCurrent: false, actualRemaining: nil, avoidRect: nil)
                } else {
                    drawCenteredText("–",
                                     in: NSRect(x: box.minX, y: box.midY - 7, width: box.width, height: 14),
                                     font: Self.dashFont,
                                     color: NSColor.labelColor.withAlphaComponent(0.28))
                }

            case .future:
                let fill = isDark
                    ? NSColor.white.withAlphaComponent(isHovered ? 0.06 : 0.03)
                    : NSColor.black.withAlphaComponent(isHovered ? 0.07 : 0.04)
                fill.setFill()
                path.fill()

                if let expected = cell.expectedRemaining {
                    drawExpectedLine(expected, in: box, clipPath: path, isDark: isDark,
                                     isCurrent: false, actualRemaining: nil, avoidRect: nil)
                }

                let dashed = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 6.5, yRadius: 6.5)
                dashed.setLineDash([2.5, 2.5], count: 2, phase: 0)
                NSColor.labelColor.withAlphaComponent(isHovered ? 0.34 : 0.20).setStroke()
                dashed.lineWidth = 0.75
                dashed.stroke()
            }

            let labelColor: NSColor = (cell.isCurrent || isHovered) ? .labelColor : .secondaryLabelColor
            drawCenteredText(cell.axisLabel,
                             in: NSRect(x: box.minX - 2, y: box.maxY + 4.5, width: box.width + 4, height: 14),
                             font: cell.isCurrent ? Self.axisBoldFont : Self.axisRegularFont,
                             color: labelColor)
        }
    }

    private func drawExpectedLine(_ expected: Double, in box: NSRect, clipPath: NSBezierPath,
                                  isDark: Bool, isCurrent: Bool, actualRemaining: Double?, avoidRect: NSRect?) {
        guard expected > 4, expected < 96 else { return }
        let y = round(box.maxY - box.height * CGFloat(expected / 100)) + 0.5
        let insideWater = actualRemaining.map { expected <= $0 } ?? false

        let lineColor: NSColor
        if isCurrent {
            if insideWater {
                lineColor = isDark
                    ? NSColor(calibratedWhite: 0.10, alpha: 0.72)
                    : NSColor.white.withAlphaComponent(0.82)
            } else {
                lineColor = isDark
                    ? NSColor.white.withAlphaComponent(0.68)
                    : NSColor.black.withAlphaComponent(0.56)
            }
        } else {
            if insideWater {
                lineColor = isDark
                    ? NSColor(calibratedWhite: 0.12, alpha: 0.36)
                    : NSColor.white.withAlphaComponent(0.45)
            } else {
                lineColor = NSColor.labelColor.withAlphaComponent(0.24)
            }
        }

        NSGraphicsContext.saveGraphicsState()
        clipPath.addClip()
        lineColor.setStroke()

        let overlapsText = avoidRect.map { y >= $0.minY - 1 && y <= $0.maxY + 1 } ?? false
        let line = NSBezierPath()
        if overlapsText {
            // Draw crisp left & right side ticks so the line never cuts through cell digits
            let tickLen: CGFloat = isCurrent ? 5.5 : 4.5
            line.move(to: NSPoint(x: box.minX + 1.5, y: y))
            line.line(to: NSPoint(x: box.minX + 1.5 + tickLen, y: y))
            line.move(to: NSPoint(x: box.maxX - 1.5 - tickLen, y: y))
            line.line(to: NSPoint(x: box.maxX - 1.5, y: y))
        } else {
            line.move(to: NSPoint(x: box.minX + 2.5, y: y))
            line.line(to: NSPoint(x: box.maxX - 2.5, y: y))
            line.setLineDash([2.5, 2.0], count: 2, phase: 0)
        }
        line.lineWidth = isCurrent ? 1.25 : 0.9
        line.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawCenteredText(_ text: String, in rect: NSRect, font: NSFont, color: NSColor) {
        let attr = NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: Self.centeredStyle
        ])
        attr.draw(in: rect)
    }
}
