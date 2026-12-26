//
//  ControlPanelView.swift
//  Stats
//
//  Content of the control panel: a summary followed by one card per group of settings.
//

import Cocoa
import Kit

internal class ControlPanelView: PopupWrapper {
    private static let width: CGFloat = 340
    
    private let reader = SystemSummaryReader()
    private var timer: Timer? = nil
    private var state: ControlState? = nil
    private var fans: String? = nil
    
    private var stats: [StatView] = []
    private var power: ChoiceCard<PowerMode>? = nil
    private var screen: ScreenCard? = nil
    private var battery: ChoiceCard<Int>? = nil
    private var keyboard: KeyboardCard? = nil
    private var awake: ChoiceCard<Int>? = nil
    
    init() {
        super.init(.combined, frame: NSRect(x: 0, y: 0, width: Self.width, height: 0))
        self.title = ControlPanel.title
        self.orientation = .vertical
        self.spacing = 0
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func loadContent() {
        self.addSection(self.summaryView())
        self.rebuild()
    }
    
    override func unloadContent() {
        self.stats = []
        self.power = nil
        self.screen = nil
        self.battery = nil
        self.keyboard = nil
        self.awake = nil
    }
    
    override func appear() {
        guard self.contentLoaded, self.timer == nil else { return }
        self.reader.reset()
        self.update()
        
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
    
    override func disappear() {
        self.timer?.invalidate()
        self.timer = nil
    }
    
    private func tick() {
        self.reader.read { [weak self] in self?.render($0) }
        self.update()
    }
    
    internal func update() {
        guard self.contentLoaded else { return }
        SystemControls.shared.read { [weak self] state in
            guard let self, self.contentLoaded else { return }
            let isSameLayout = self.state.map { Self.layout($0) == Self.layout(state) } ?? false
            self.state = state
            if !isSameLayout {
                self.rebuild()
            }
            self.render(state)
        }
    }
    
    // MARK: - Content
    
    // the settings that are available, a card is created only for them
    private static func layout(_ state: ControlState) -> [Int] {
        [
            state.powerModes.count, state.refreshRates.reduce(0, { $0 * 1000 + $1 }), state.brightness == nil ? 0 : 1,
            state.darkMode == nil ? 0 : 1, state.nightShift == nil ? 0 : 1, state.trueTone == nil ? 0 : 1,
            state.chargeLimits.reduce(0, { $0 * 101 + $1 }), state.keyboard == nil ? 0 : 1
        ]
    }
    
    private func rebuild() {
        self.arrangedSubviews.dropFirst().forEach {
            self.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        self.power = nil
        self.screen = nil
        self.battery = nil
        self.keyboard = nil
        
        let update: () -> Void = { [weak self] in self?.update() }
        if let state = self.state {
            if state.powerModes.count > 1 {
                let icons: [PowerMode: String] = [.low: "leaf", .automatic: "gauge.medium", .high: "bolt.fill"]
                let colors: [PowerMode: NSColor] = [.low: .systemGreen, .automatic: .systemBlue, .high: .systemRed]
                let card = ChoiceCard(symbol: "gauge.medium", title: localizedString("Power mode"), choices: state.powerModes.map {
                    Choice(value: $0, title: $0.title, symbol: icons[$0], color: colors[$0])
                }) { SystemControls.shared.setPowerMode($0, completion: update) }
                self.addSection(card)
                self.power = card
            }
            if !state.refreshRates.isEmpty || state.brightness != nil {
                let card = ScreenCard(state, update: update)
                self.addSection(card)
                self.screen = card
            }
            if !state.chargeLimits.isEmpty {
                let card = ChoiceCard(symbol: "battery.75", title: localizedString("Charge limit"), choices: state.chargeLimits.map {
                    Choice(value: $0, title: "\($0)%")
                }) { SystemControls.shared.setChargeLimit($0, completion: update) }
                self.addSection(card)
                self.battery = card
            }
            if state.keyboard != nil {
                let card = KeyboardCard(update: update)
                self.addSection(card)
                self.keyboard = card
            }
        }
        
        let awake = ChoiceCard(symbol: "cup.and.saucer.fill", title: localizedString("Keep awake"), choices: [
            Choice(value: -1, title: localizedString("Off")),
            Choice(value: 1, title: "1 h"),
            Choice(value: 4, title: "4 h"),
            Choice(value: 0, title: localizedString("Always"))
        ]) { $0 < 0 ? KeepAwake.shared.stop() : KeepAwake.shared.start(hours: $0) }
        awake.toolTip = localizedString("Prevents sleep when the Mac is idle. The display can still turn off, and closing the lid still sleeps.")
        self.addSection(awake)
        self.awake = awake
        
        self.resizeToFitContent()
    }
    
    private func summaryView() -> NSView {
        self.stats = ["CPU", "GPU", "RAM", localizedString("Power")].map { StatView($0) }
        let view = Card(height: 46)
        let width = Self.width / CGFloat(self.stats.count)
        for (i, stat) in self.stats.enumerated() {
            stat.frame = NSRect(x: CGFloat(i) * width, y: 0, width: width, height: 46)
            view.addSubview(stat)
        }
        return view
    }
    
    // MARK: - Render
    
    private func render(_ value: SystemSummary) {
        guard self.stats.count == 4 else { return }
        let percentage = { (value: Double?) -> String in value.map { "\(Int(($0 * 100).rounded()))%" } ?? "–" }
        let watts = { (value: Double) -> String in String(format: "%.1f W", value) }
        self.stats[0].set(percentage(value.cpu), value.temperature.map { temperature($0) })
        self.stats[1].set(percentage(value.gpu), nil)
        self.stats[2].set(percentage(value.ram), value.ram.map { _ in String(format: "%.1f GB", Double(value.usedMemory) / 1_073_741_824) })
        self.stats[3].set((value.systemPower ?? value.cpuPower).map(watts) ?? "–", nil)
        self.stats[3].toolTip = value.cpuPower.map { "CPU: \(watts($0))" }
        
        if !value.fans.isEmpty {
            let speed = Int(value.fans.max() ?? 0)
            self.fans = speed > 0 ? "\(speed) RPM" : localizedString("Fans off")
        }
    }
    
    private func render(_ state: ControlState) {
        self.power?.select(state.powerMode, status: state.powerMode?.title)
        // macOS has a separate mode for each power source
        let source = state.battery == nil ? nil : state.onBattery ? localizedString("On battery") : localizedString("On charger")
        self.power?.detail = [source, self.fans].compactMap { $0 }.joined(separator: " · ")
        self.power?.toolTip = localizedString("macOS keeps one mode for the battery and one for the charger. This changes the one in use.")
        self.screen?.render(state)
        self.keyboard?.render(state)
        
        self.battery?.select(state.chargeLimit, status: state.chargeLimit.map { "\($0)%" })
        if let battery = state.battery {
            var text = "\(battery.level)%"
            if let minutes = battery.minutes {
                let time = String(format: "%d:%02d", minutes / 60, minutes % 60)
                text += " · " + (battery.isCharging ? "\(time) \(localizedString("to full"))" : "\(time) \(localizedString("left"))")
            } else if !state.onBattery && !battery.isCharging {
                text += " · " + localizedString("Not charging")
            }
            self.battery?.detail = text
        }
        
        let awake = KeepAwake.shared
        self.awake?.select(awake.isActive ? awake.hours : -1, status: awake.isActive ? localizedString("On") : localizedString("Off"))
        self.awake?.detail = awake.end.map { "\(localizedString("Until")) \(DateFormatter.localizedString(from: $0, dateStyle: .none, timeStyle: .short))" } ?? ""
    }
}

// MARK: - Cards

private class Card: NSView {
    override var isFlipped: Bool { true }
    
    init(height: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: 340, height: height))
        self.heightAnchor.constraint(equalToConstant: height).isActive = true
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    // one row of equal buttons
    fileprivate func arrange(_ buttons: [NSView], y: CGFloat, height: CGFloat) {
        let gap: CGFloat = 8
        let width = (self.frame.width - gap * CGFloat(buttons.count - 1)) / CGFloat(buttons.count)
        for (i, button) in buttons.enumerated() {
            button.frame = NSRect(x: CGFloat(i) * (width + gap), y: y, width: width, height: height)
            self.addSubview(button)
        }
    }
}

private class StatView: NSView {
    private let value = label(size: 17, weight: .semibold, color: .labelColor)
    private let detail = label(size: 11, weight: .regular, color: .secondaryLabelColor)
    private let title: String
    
    override var isFlipped: Bool { true }
    
    init(_ title: String) {
        self.title = title
        super.init(frame: .zero)
        [self.value, self.detail].forEach { $0.alignment = .center; self.addSubview($0) }
        self.set("–", nil)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func layout() {
        super.layout()
        self.value.frame = NSRect(x: 0, y: 3, width: self.bounds.width, height: 22)
        self.detail.frame = NSRect(x: 0, y: 26, width: self.bounds.width, height: 16)
    }
    
    fileprivate func set(_ value: String, _ detail: String?) {
        let text = detail.map { "\(self.title) \($0)" } ?? self.title
        if self.value.stringValue != value { self.value.stringValue = value }
        if self.detail.stringValue != text { self.detail.stringValue = text }
    }
}

private class CardHeader: NSView {
    private let icon = NSImageView()
    private let titleField = label(size: 13, weight: .semibold, color: .labelColor)
    private let detailField = label(size: 12, weight: .regular, color: .secondaryLabelColor)
    private let title: String
    
    override var isFlipped: Bool { true }
    
    init(symbol: String, title: String) {
        self.title = title
        super.init(frame: NSRect(x: 0, y: 2, width: 340, height: 20))
        self.icon.image = iconFromSymbol(name: symbol, scale: .medium)
        self.icon.contentTintColor = .labelColor
        self.icon.frame = NSRect(x: 0, y: 1, width: 20, height: 18)
        self.detailField.alignment = .right
        [self.icon, self.titleField, self.detailField].forEach { self.addSubview($0) }
        self.set(status: nil)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    fileprivate var detail: String {
        get { self.detailField.stringValue }
        set {
            guard newValue != self.detailField.stringValue else { return }
            self.detailField.stringValue = newValue
            self.arrange()
        }
    }
    
    fileprivate func set(status: String?) {
        let text = status.map { "\(self.title): \($0)" } ?? self.title
        guard text != self.titleField.stringValue else { return }
        self.titleField.stringValue = text
        self.arrange()
    }
    
    private func arrange() {
        // the title is more important, so the detail gets only the space that is left
        let title = ceil(self.titleField.intrinsicContentSize.width) + 4
        let detail = min(ceil(self.detailField.intrinsicContentSize.width) + 4, max(self.bounds.width - 26 - title - 8, 0))
        self.detailField.frame = NSRect(x: self.bounds.width - detail, y: 2, width: detail, height: 16)
        self.titleField.frame = NSRect(x: 26, y: 1, width: self.bounds.width - 26 - detail - 8, height: 18)
    }
}

private struct Choice<T: Equatable> {
    let value: T
    let title: String
    var symbol: String? = nil
    var color: NSColor? = nil
}

private class ChoiceCard<T: Equatable>: Card {
    private let header: CardHeader
    private let buttons: [ChoiceButton]
    private let choices: [Choice<T>]
    
    fileprivate var detail: String {
        get { self.header.detail }
        set { self.header.detail = newValue }
    }
    
    init(symbol: String, title: String, choices: [Choice<T>], action: @escaping (T) -> Void) {
        self.header = CardHeader(symbol: symbol, title: title)
        self.choices = choices
        self.buttons = choices.map { choice in
            ChoiceButton(choice.title, symbol: choice.symbol, color: choice.color, group: title) { action(choice.value) }
        }
        let height: CGFloat = choices.contains(where: { $0.symbol != nil }) ? 58 : 30
        super.init(height: 30 + height + 4)
        self.addSubview(self.header)
        self.arrange(self.buttons, y: 30, height: height)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    fileprivate func select(_ value: T?, status: String?) {
        self.header.set(status: status)
        zip(self.buttons, self.choices).forEach { $0.isSelected = $1.value == value }
    }
}

private class ScreenCard: Card {
    private let header = CardHeader(symbol: "laptopcomputer", title: localizedString("Screen"))
    private var rates: [(Int?, ChoiceButton)] = []
    private var slider: ValueSlider? = nil
    private var darkMode: ChoiceButton? = nil
    private var nightShift: ChoiceButton? = nil
    private var trueTone: ChoiceButton? = nil
    
    init(_ state: ControlState, update: @escaping () -> Void) {
        let hasToggles = state.darkMode != nil || state.nightShift != nil || state.trueTone != nil
        var height: CGFloat = 30
        let ratesY = height
        if !state.refreshRates.isEmpty { height += 38 }
        let sliderY = height
        if state.brightness != nil { height += 32 }
        let togglesY = height
        if hasToggles { height += 38 }
        super.init(height: height - 4)
        self.addSubview(self.header)
        
        let controls = SystemControls.shared
        if !state.refreshRates.isEmpty {
            let title = localizedString("Refresh rate")
            let automatic = ChoiceButton(localizedString("Auto"), group: title) { controls.setRefreshRate(nil, completion: update) }
            automatic.toolTip = localizedString("Slower on battery, faster on a power adapter")
            self.rates = [(nil, automatic)] + state.refreshRates.map { rate in
                (rate, ChoiceButton("\(rate) Hz", group: title) { controls.setRefreshRate(rate, completion: update) })
            }
            self.arrange(self.rates.map { $0.1 }, y: ratesY, height: 30)
        }
        if state.brightness != nil {
            let slider = ValueSlider(localizedString("Brightness"), symbols: ("sun.min", "sun.max")) { controls.setBrightness($0) }
            slider.frame = NSRect(x: 0, y: sliderY, width: self.frame.width, height: 24)
            self.addSubview(slider)
            self.slider = slider
        }
        if hasToggles {
            if state.darkMode != nil {
                self.darkMode = ChoiceButton(localizedString("Dark mode"), isToggle: true) { [weak self] in
                    controls.setDarkMode(self?.darkMode?.isSelected == false, completion: update)
                }
            }
            if state.nightShift != nil {
                self.nightShift = ChoiceButton(localizedString("Night Shift"), isToggle: true) { [weak self] in
                    controls.setNightShift(self?.nightShift?.isSelected == false, completion: update)
                }
            }
            if state.trueTone != nil {
                self.trueTone = ChoiceButton(localizedString("True Tone"), isToggle: true) { [weak self] in
                    controls.setTrueTone(self?.trueTone?.isSelected == false, completion: update)
                }
            }
            self.arrange([self.darkMode, self.nightShift, self.trueTone].compactMap { $0 }, y: togglesY, height: 30)
        }
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    fileprivate func render(_ state: ControlState) {
        self.header.set(status: state.refreshRate.map { "\($0) Hz" })
        self.header.detail = state.brightness.map { "\(Int(($0 * 100).rounded()))%" } ?? ""
        let selected = state.isRefreshRateAutomatic ? nil : state.refreshRate
        self.rates.forEach { $0.1.isSelected = $0.0 == selected }
        if let value = state.brightness { self.slider?.set(value) }
        self.darkMode?.isSelected = state.darkMode ?? false
        self.nightShift?.isSelected = state.nightShift ?? false
        self.trueTone?.isSelected = state.trueTone ?? false
    }
}

private class KeyboardCard: Card {
    private let header = CardHeader(symbol: "keyboard", title: localizedString("Keyboard light"))
    private let slider: ValueSlider
    private var automatic: ChoiceButton? = nil
    
    init(update: @escaping () -> Void) {
        self.slider = ValueSlider(localizedString("Keyboard light"), symbols: ("light.min", "light.max")) { SystemControls.shared.setKeyboardBrightness($0) }
        super.init(height: 62)
        let automatic = ChoiceButton(localizedString("Auto"), isToggle: true) { [weak self] in
            SystemControls.shared.setKeyboardAutomatic(self?.automatic?.isSelected == false, completion: update)
        }
        automatic.toolTip = localizedString("Adjusts the keyboard light to the ambient light")
        automatic.frame = NSRect(x: self.frame.width - 64, y: 30, width: 64, height: 28)
        self.slider.frame = NSRect(x: 0, y: 32, width: self.frame.width - 64 - 12, height: 24)
        self.automatic = automatic
        [self.header, self.slider, automatic].forEach { self.addSubview($0) }
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    fileprivate func render(_ state: ControlState) {
        guard let value = state.keyboard else { return }
        self.slider.set(value)
        // macOS keeps the light off in bright surroundings and ignores a new level
        self.slider.isEnabled = !state.isKeyboardSuppressed
        self.automatic?.isSelected = state.isKeyboardAutomatic
        self.header.detail = state.isKeyboardSuppressed ? localizedString("Off in bright light") : "\(Int((value * 100).rounded()))%"
    }
}

// MARK: - Controls

private func label(size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSTextField {
    let field = NSTextField(labelWithString: "")
    field.font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    field.textColor = color
    field.lineBreakMode = .byTruncatingTail
    return field
}

// A tile with an outline when it is selected.
private class ChoiceButton: NSButton {
    private let symbol: NSImage?
    private let color: NSColor?
    private let handler: () -> Void
    
    fileprivate var isSelected: Bool = false {
        didSet {
            guard self.isSelected != oldValue else { return }
            self.setAccessibilityValue(self.isSelected)
            self.needsDisplay = true
        }
    }
    private var isHovered: Bool = false {
        didSet { if self.isHovered != oldValue { self.needsDisplay = true } }
    }
    
    init(_ title: String, symbol: String? = nil, color: NSColor? = nil, group: String? = nil, isToggle: Bool = false, handler: @escaping () -> Void) {
        self.symbol = symbol.map { iconFromSymbol(name: $0, scale: .xlarge) }
        self.color = color
        self.handler = handler
        super.init(frame: .zero)
        self.title = title
        self.isBordered = false
        self.focusRingType = .none
        self.setButtonType(.momentaryChange)
        self.target = self
        self.action = #selector(self.click)
        self.setAccessibilityRole(isToggle ? .checkBox : .radioButton)
        self.setAccessibilityLabel(group.map { "\($0): \(title)" } ?? title)
        self.setAccessibilityValue(false)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override var isHighlighted: Bool {
        didSet { self.needsDisplay = true }
    }
    
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        self.trackingAreas.forEach { self.removeTrackingArea($0) }
        self.addTrackingArea(NSTrackingArea(rect: self.bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil))
    }
    
    override func mouseEntered(with event: NSEvent) { self.isHovered = true }
    override func mouseExited(with event: NSEvent) { self.isHovered = false }
    
    @objc private func click() {
        self.handler()
    }
    
    override func draw(_ dirtyRect: NSRect) {
        let accent = self.color ?? .labelColor
        let shape = NSBezierPath(roundedRect: self.bounds, xRadius: 8, yRadius: 8)
        NSColor.labelColor.withAlphaComponent(self.isHighlighted ? 0.18 : self.isHovered ? 0.12 : 0.07).setFill()
        shape.fill()
        if self.isSelected {
            if self.color != nil {
                accent.withAlphaComponent(0.12).setFill()
                shape.fill()
            }
            let border = NSBezierPath(roundedRect: self.bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7)
            border.lineWidth = 2
            accent.setStroke()
            border.stroke()
        }
        
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        let text = NSAttributedString(string: self.title, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: self.isSelected ? .semibold : .regular),
            .foregroundColor: self.isSelected ? NSColor.labelColor : NSColor.secondaryLabelColor,
            .paragraphStyle: paragraph
        ])
        let height = ceil(text.size().height)
        let textY = self.symbol == nil ? (self.bounds.height - height) / 2 : self.bounds.height - height - 8
        text.draw(in: NSRect(x: 4, y: textY.rounded(), width: self.bounds.width - 8, height: height))
        
        if let symbol = self.symbol {
            let tint = self.isSelected ? accent : .secondaryLabelColor
            let image = NSImage(size: symbol.size, flipped: false) { rect in
                symbol.draw(in: rect)
                tint.set()
                rect.fill(using: .sourceIn)
                return true
            }
            let center = textY / 2 + 2
            image.draw(in: NSRect(
                x: (self.bounds.midX - symbol.size.width / 2).rounded(),
                y: (center - symbol.size.height / 2).rounded(),
                width: symbol.size.width,
                height: symbol.size.height
            ), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
}

private class ValueSlider: NSView {
    private let slider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let icons: [NSImageView]
    private let handler: (Float) -> Void
    private var lastChange: Date = .distantPast
    
    fileprivate var isEnabled: Bool {
        get { self.slider.isEnabled }
        set { if newValue != self.slider.isEnabled { self.slider.isEnabled = newValue } }
    }
    
    init(_ title: String, symbols: (String, String), handler: @escaping (Float) -> Void) {
        self.handler = handler
        self.icons = [symbols.0, symbols.1].map {
            let view = NSImageView(image: iconFromSymbol(name: $0, scale: .small))
            view.contentTintColor = .secondaryLabelColor
            return view
        }
        super.init(frame: .zero)
        self.slider.controlSize = .small
        self.slider.isContinuous = true
        self.slider.trackFillColor = .labelColor
        self.slider.target = self
        self.slider.action = #selector(self.change)
        self.slider.setAccessibilityLabel(title)
        self.icons.forEach { self.addSubview($0) }
        self.addSubview(self.slider)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func layout() {
        super.layout()
        self.icons[0].frame = NSRect(x: 0, y: 0, width: 20, height: self.bounds.height)
        self.icons[1].frame = NSRect(x: self.bounds.width - 20, y: 0, width: 20, height: self.bounds.height)
        self.slider.frame = NSRect(x: 24, y: 0, width: self.bounds.width - 48, height: self.bounds.height)
    }
    
    @objc private func change() {
        self.lastChange = Date()
        self.handler(self.slider.floatValue)
    }
    
    // The hardware fades to a new value, so a reading taken during a change would move the knob back.
    fileprivate func set(_ value: Float) {
        guard Date().timeIntervalSince(self.lastChange) > 1, abs(self.slider.floatValue - value) > 0.004 else { return }
        self.slider.floatValue = value
    }
}
