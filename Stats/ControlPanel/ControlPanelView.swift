//
//  ControlPanelView.swift
//  Stats
//
//  Content of the control panel, laid out as the Control Center of macOS.
//

import Cocoa
import Kit

internal class ControlPanelView: PopupWrapper {
    private let reader = SystemSummaryReader()
    private var timer: Timer? = nil
    private var state: ControlState? = nil
    private var summary: SystemSummary? = nil
    
    private var grid: GridView? = nil
    private var stats: StatsTile? = nil
    private var power: ModeTile? = nil
    private var fans: ModeTile? = nil
    private var curve: CurveTile? = nil
    private var showsCurve: Bool = false
    private var awake: PillTile? = nil
    private var battery: PillTile? = nil
    private var refreshRate: CircleButton? = nil
    private var darkMode: CircleButton? = nil
    private var nightShift: CircleButton? = nil
    private var trueTone: CircleButton? = nil
    private var display: SliderTile? = nil
    private var keyboard: SliderTile? = nil
    
    override var padding: CGFloat { 0 }
    override var hasActivityMonitor: Bool { false }
    
    init() {
        super.init(.combined, frame: NSRect(x: 0, y: 0, width: PopupGrid.width, height: 0))
        self.title = ControlPanel.title
        self.orientation = .vertical
        self.spacing = 0
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func loadContent() {
        self.rebuild()
    }
    
    override func unloadContent() {
        self.releaseTiles()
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
    
    // The first reading decides which tiles are shown, without it the panel would grow after it is opened.
    internal func preload() {
        SystemControls.shared.read { [weak self] in self?.state = $0 }
    }
    
    private func tick() {
        self.reader.read { [weak self] value in
            self?.summary = value
            self?.renderSummary()
        }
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
            self.render()
        }
    }
    
    // MARK: - Content
    
    // the settings that are available, a tile is created only for them
    private static func layout(_ state: ControlState) -> [Bool] {
        [
            state.powerModes.contains(.high), state.powerModes.isEmpty, state.battery == nil, state.refreshRates.isEmpty, state.brightness == nil,
            state.darkMode == nil, state.nightShift == nil, state.trueTone == nil, state.keyboard == nil
        ]
    }
    
    private func releaseTiles() {
        self.grid = nil
        self.stats = nil
        self.power = nil
        self.fans = nil
        self.curve = nil
        self.awake = nil
        self.battery = nil
        self.refreshRate = nil
        self.darkMode = nil
        self.nightShift = nil
        self.trueTone = nil
        self.display = nil
        self.keyboard = nil
    }
    
    private func rebuild() {
        self.arrangedSubviews.forEach {
            self.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        self.releaseTiles()
        
        let controls = SystemControls.shared
        let update: () -> Void = { [weak self] in self?.update() }
        let state = self.state ?? ControlState()
        let grid = GridView()
        
        let awake = PillTile(localizedString("Keep Awake"), symbol: "cup.and.saucer.fill", color: .systemOrange) { [weak self] in self?.awakeMenu() ?? NSMenu() }
        awake.toggle = { KeepAwake.shared.isActive ? KeepAwake.shared.stop() : KeepAwake.shared.start(hours: 0) }
        awake.toolTip = localizedString("Prevents sleep when the Mac is idle. The display can still turn off, and closing the lid still sleeps.")
        grid.add(awake, columns: 2)
        self.awake = awake
        
        let stats = StatsTile()
        grid.add(stats, columns: 2, rows: 2)
        self.stats = stats
        
        if state.battery != nil {
            let battery = PillTile(localizedString("Battery"), symbol: "battery.75", color: .systemGreen) { [weak self] in self?.batteryMenu() ?? NSMenu() }
            grid.add(battery, columns: 2)
            self.battery = battery
        }
        if !state.powerModes.isEmpty {
            let symbols: [PowerMode: String] = [.low: "leaf.fill", .automatic: "gauge.medium", .high: "bolt.fill"]
            let colors: [PowerMode: NSColor] = [.low: .systemGreen, .automatic: .systemBlue, .high: .systemRed]
            let power = ModeTile(localizedString("Power Mode"), state.powerModes.map { mode in
                ModeTile.Option(id: "\(mode)", title: mode.title, symbol: symbols[mode] ?? "", color: colors[mode] ?? .systemBlue) {
                    controls.setPowerMode(mode, completion: update)
                }
            })
            power.toolTip = localizedString("macOS keeps one mode for the battery and one for the charger. This changes the one in use.")
            grid.add(power, columns: 4)
            self.power = power
        }
        if FanControl.isAvailable {
            self.addFans(to: grid)
        }
        
        if !state.refreshRates.isEmpty {
            let button = CircleButton(localizedString("Refresh rate"), color: .systemBlue)
            button.handler = { [weak self, weak button] in
                guard let self, let button else { return }
                self.refreshRateMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 4), in: button)
            }
            grid.add(button)
            self.refreshRate = button
        }
        if state.darkMode != nil {
            let button = CircleButton(localizedString("Dark Mode"), symbol: "circle.lefthalf.filled", color: .systemBlue)
            button.handler = { [weak button] in controls.setDarkMode(button?.isActive == false, completion: update) }
            grid.add(button)
            self.darkMode = button
        }
        if state.nightShift != nil {
            let button = CircleButton(localizedString("Night Shift"), symbol: "moon.haze.fill", color: .systemOrange)
            button.handler = { [weak button] in controls.setNightShift(button?.isActive == false, completion: update) }
            grid.add(button)
            self.nightShift = button
        }
        if state.trueTone != nil {
            let button = CircleButton(localizedString("True Tone"), symbol: "sun.max.fill", color: .systemBlue)
            button.handler = { [weak button] in controls.setTrueTone(button?.isActive == false, completion: update) }
            grid.add(button)
            self.trueTone = button
        }
        
        if state.brightness != nil {
            let tile = SliderTile(localizedString("Display"), symbols: ("sun.min.fill", "sun.max.fill")) { controls.setBrightness($0) }
            grid.add(tile, columns: 4)
            self.display = tile
        }
        if state.keyboard != nil {
            let button = CircleButton(localizedString("Automatic keyboard light"), symbol: "a.circle", color: .systemBlue, isInner: true)
            button.handler = { [weak button] in controls.setKeyboardAutomatic(button?.isActive == false, completion: update) }
            let tile = SliderTile(localizedString("Keyboard"), symbols: ("light.min", "light.max"), button: button) { controls.setKeyboardBrightness($0) }
            grid.add(tile, columns: 4)
            self.keyboard = tile
        }
        
        self.addSection(grid)
        self.grid = grid
        
        self.render()
        self.renderSummary()
        self.resizeToFitContent()
    }
    
    // MARK: - Fans
    
    private func addFans(to grid: GridView) {
        let set = { [weak self] (mode: FanMode) in
            guard let self else { return }
            FanControl.shared.set(mode, profile: self.state?.powerMode) { [weak self] in
                guard let self else { return }
                let isCurve = FanControl.shared.mode(self.state?.powerMode) == .curve
                self.setCurve(visible: mode == .curve && isCurve)
                self.renderFans()
            }
        }
        let tile = ModeTile(localizedString("Fans"), [
            ModeTile.Option(id: FanMode.automatic.rawValue, title: FanMode.automatic.title, symbol: "a.circle", color: .systemBlue) { set(.automatic) },
            ModeTile.Option(id: FanMode.curve.rawValue, title: FanMode.curve.title, symbol: "point.topleft.down.to.point.bottomright.curvepath", color: .systemTeal) { set(.curve) },
            ModeTile.Option(id: FanMode.full.rawValue, title: FanMode.full.title, symbol: "fan.fill", color: .systemRed) { set(.full) }
        ])
        tile.toolTip = localizedString("Every power mode has its own fan setting. Click to show the curve.")
        tile.open = { [weak self] in self.map { $0.setCurve(visible: !$0.showsCurve) } }
        grid.add(tile, columns: 4)
        self.fans = tile
        
        guard self.showsCurve else { return }
        let curve = CurveTile()
        curve.changed = { [weak self] value in
            guard let self else { return }
            FanControl.shared.set(value, profile: self.state?.powerMode)
        }
        curve.choices = { [weak self, weak curve] in
            guard let self, let curve else { return NSMenu() }
            let profile = self.state?.powerMode
            let current = FanControl.shared.curve(profile)
            let presets: [(String, FanCurve)] = [
                (localizedString("Quiet"), .quiet), (localizedString("Balanced"), .balanced), (localizedString("Cool"), .cool)
            ]
            let menu = choiceMenu(title: localizedString("Curve"), presets.map { name, value in
                (name, value == current, {
                    curve.curve = value
                    FanControl.shared.set(value, profile: profile)
                })
            })
            let response = FanControl.shared.response(profile)
            menu.addItem(NSMenuItem.separator())
            addChoices(to: menu, title: localizedString("Fan response"), FanResponse.allCases.map { value in
                (value.title, value == response, { FanControl.shared.set(value, profile: profile) })
            })
            return menu
        }
        grid.add(curve, columns: 4, rows: 3)
        self.curve = curve
    }
    
    private func setCurve(visible: Bool) {
        guard self.showsCurve != visible else { return }
        self.showsCurve = visible
        self.rebuild()
    }
    
    private func renderFans() {
        guard let tile = self.fans else { return }
        let control = FanControl.shared
        let profile = self.state?.powerMode
        let mode = control.mode(profile)
        let hasFailed = mode != .automatic && control.hasFailed
        
        var speed = ""
        if let fans = self.summary?.fans, !fans.isEmpty {
            let values = fans.map { Int($0.rounded()) }
            speed = values.contains(where: { $0 > 0 }) ? values.map(String.init).joined(separator: " · ") + " RPM" : localizedString("Fans off")
        }
        tile.render(mode.rawValue, title: hasFailed ? localizedString("Not available, macOS is in control") : mode.title, detail: speed)
        
        let status = mode == .automatic ? nil : control.status
        let temperature = status?.temperature ?? self.summary?.temperature
        self.curve?.render(control.curve(profile), profile: profile, isUsed: mode == .curve && !hasFailed, temperature: temperature, level: mode == .curve && !hasFailed ? status?.level : nil)
    }
    
    // MARK: - Menus
    
    private func awakeMenu() -> NSMenu {
        let awake = KeepAwake.shared
        let selected = awake.isActive ? awake.hours : nil
        return choiceMenu([
            (localizedString("Off"), !awake.isActive, { awake.stop() }),
            (localizedString("For 1 hour"), selected == 1, { awake.start(hours: 1) }),
            (localizedString("For 4 hours"), selected == 4, { awake.start(hours: 4) }),
            (localizedString("Always"), selected == 0, { awake.start(hours: 0) })
        ])
    }
    
    private func batteryMenu() -> NSMenu {
        guard let state = self.state, !state.chargeLimits.isEmpty else { return NSMenu() }
        return choiceMenu(title: localizedString("Charge limit"), state.chargeLimits.map { limit in
            ("\(limit)%", state.chargeLimit == limit, { [weak self] in
                SystemControls.shared.setChargeLimit(limit) { self?.update() }
            })
        })
    }
    
    private func refreshRateMenu() -> NSMenu {
        guard let state = self.state, let slow = state.refreshRates.first, let fast = state.refreshRates.last else { return NSMenu() }
        let set = { [weak self] (value: Int?) in SystemControls.shared.setRefreshRate(value) { self?.update() } }
        let automatic = "\(localizedString("Automatic")) (\(slow) Hz \(localizedString("on battery")), \(fast) Hz \(localizedString("on charger")))"
        return choiceMenu(title: localizedString("Refresh rate"), [
            (automatic, state.isRefreshRateAutomatic, { set(nil) })
        ] + state.refreshRates.map { rate in
            ("\(rate) Hz", !state.isRefreshRateAutomatic && state.refreshRate == rate, { set(rate) })
        })
    }
    
    // MARK: - Render
    
    private func renderSummary() {
        guard let value = self.summary else { return }
        self.stats?.render(value)
        self.renderPower()
    }
    
    private func renderPower() {
        guard let state = self.state else { return }
        var details: [String] = []
        if state.battery != nil {
            details.append(state.onBattery ? localizedString("On battery") : localizedString("On charger"))
        }
        self.power?.render(state.powerMode.map { "\($0)" }, title: state.powerMode?.title ?? "", detail: details.joined(separator: " · "))
        self.renderFans()
    }
    
    private func render() {
        let awake = KeepAwake.shared
        let until = awake.end.map { "\(localizedString("Until")) \(DateFormatter.localizedString(from: $0, dateStyle: .none, timeStyle: .short))" }
        self.awake?.render(isActive: awake.isActive, lines: [awake.isActive ? until ?? localizedString("On") : localizedString("Off")])
        
        guard let state = self.state else { return }
        self.renderPower()
        
        if let battery = state.battery {
            var lines: [String] = []
            if let minutes = battery.minutes {
                let time = String(format: "%d:%02d", minutes / 60, minutes % 60)
                lines.append("\(time) \(battery.isCharging ? localizedString("to full") : localizedString("left"))")
            } else if !state.onBattery {
                lines.append(battery.isCharging ? localizedString("Charging") : localizedString("Not charging"))
            }
            if let limit = state.chargeLimit {
                lines.append("\(localizedString("Limit")) \(limit)%")
            }
            self.battery?.render(title: "\(battery.level)%", isActive: !state.onBattery, lines: lines)
        }
        
        if let rate = state.refreshRate {
            self.refreshRate?.set(text: "\(rate)", detail: state.isRefreshRateAutomatic ? localizedString("Auto") : "Hz")
        }
        self.darkMode?.isActive = state.darkMode ?? false
        self.nightShift?.isActive = state.nightShift ?? false
        self.trueTone?.isActive = state.trueTone ?? false
        
        if let value = state.brightness {
            self.display?.render(value)
        }
        if let value = state.keyboard {
            // macOS keeps the light off in bright surroundings and ignores a new level
            self.keyboard?.render(value, isEnabled: !state.isKeyboardSuppressed, detail: state.isKeyboardSuppressed ? localizedString("Off in bright light") : "")
            self.keyboard?.button?.isActive = state.isKeyboardAutomatic
        }
    }
}

// MARK: - Layout

// Places the tiles on the first free cells, so nothing has to be moved when some of them are not available.
private class GridView: NSView, PopupTileGroup {
    private var used: Set<Int> = []
    private var height: NSLayoutConstraint? = nil
    
    override var isFlipped: Bool { true }
    
    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: PopupGrid.width, height: 0))
        self.height = self.heightAnchor.constraint(equalToConstant: 0)
        self.height?.isActive = true
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    fileprivate func add(_ view: NSView, columns: Int = 1, rows: Int = 1) {
        var row = 0
        while true {
            for column in 0...(PopupGrid.columns - columns) {
                let cells = (0..<rows).flatMap { r in (0..<columns).map { (row + r) * PopupGrid.columns + column + $0 } }
                guard self.used.isDisjoint(with: cells) else { continue }
                self.used.formUnion(cells)
                view.frame = NSRect(
                    x: CGFloat(column) * (PopupGrid.cell + PopupGrid.gap),
                    y: CGFloat(row) * (PopupGrid.cell + PopupGrid.gap),
                    width: PopupGrid.length(columns),
                    height: PopupGrid.length(rows)
                )
                self.addSubview(view)
                self.height?.constant = PopupGrid.length((self.used.max() ?? 0) / PopupGrid.columns + 1)
                return
            }
            row += 1
        }
    }
}

// MARK: - Tiles

private func label(size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSTextField {
    let field = NSTextField(labelWithString: "")
    field.font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    field.textColor = color
    field.lineBreakMode = .byTruncatingTail
    return field
}

private extension NSTextField {
    func set(_ value: String) {
        if self.stringValue != value { self.stringValue = value }
    }
}

private func choiceMenu(title: String? = nil, _ items: [(String, Bool, () -> Void)]) -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    addChoices(to: menu, title: title, items)
    return menu
}

private func addChoices(to menu: NSMenu, title: String?, _ items: [(String, Bool, () -> Void)]) {
    if let title {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        menu.addItem(item)
    }
    items.forEach { menu.addItem(ActionMenuItem($0.0, isSelected: $0.1, handler: $0.2)) }
}

private extension FanResponse {
    var title: String {
        switch self {
        case .relaxed: return localizedString("Relaxed")
        case .normal: return localizedString("Normal")
        case .quick: return localizedString("Quick")
        }
    }
}

private class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void
    
    init(_ title: String, isSelected: Bool, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(self.run), keyEquivalent: "")
        self.target = self
        self.state = isSelected ? .on : .off
    }
    
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    @objc private func run() {
        self.handler()
    }
}

private class Tile: NSView, PopupTile {
    var tileRadius: CGFloat { min(self.bounds.height / 2, 32) }
    
    fileprivate var isHovered: Bool = false {
        didSet { if self.isHovered != oldValue { self.needsDisplay = true } }
    }
    fileprivate var isInteractive: Bool { false }
    
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    
    override func draw(_ dirtyRect: NSRect) {
        guard self.isHovered else { return }
        PopupStyle.hover.setFill()
        NSBezierPath(roundedRect: self.bounds, xRadius: self.tileRadius, yRadius: self.tileRadius).fill()
    }
    
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        self.trackingAreas.forEach { self.removeTrackingArea($0) }
        guard self.isInteractive else { return }
        self.addTrackingArea(NSTrackingArea(rect: self.bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil))
    }
    
    override func mouseEntered(with event: NSEvent) { self.isHovered = true }
    override func mouseExited(with event: NSEvent) { self.isHovered = false }
}

// An icon with a title and details, a click opens the choices.
private class PillTile: Tile {
    private let icon: CircleButton
    private let titleField = label(size: 13, weight: .semibold, color: .labelColor)
    private let lines = [label(size: 11, weight: .regular, color: PopupStyle.secondaryText), label(size: 11, weight: .regular, color: PopupStyle.secondaryText)]
    private let title: String
    private let choices: () -> NSMenu
    
    // what a click on the icon does, by default it opens the choices as well
    fileprivate var toggle: (() -> Void)? = nil
    
    override var isInteractive: Bool { true }
    
    init(_ title: String, symbol: String, color: NSColor, choices: @escaping () -> NSMenu) {
        self.title = title
        self.icon = CircleButton(title, symbol: symbol, color: color, isInner: true)
        self.choices = choices
        super.init(frame: .zero)
        self.icon.handler = { [weak self] in
            guard let self else { return }
            if let toggle = self.toggle { toggle() } else { self.openMenu() }
        }
        self.titleField.stringValue = title
        ([self.icon, self.titleField] + self.lines).forEach { self.addSubview($0) }
        self.setAccessibilityElement(true)
        self.setAccessibilityRole(.popUpButton)
        self.setAccessibilityLabel(title)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func layout() {
        super.layout()
        self.icon.frame = NSRect(x: 13, y: (self.bounds.height - 36) / 2, width: 36, height: 36)
        let visible = self.lines.filter { !$0.stringValue.isEmpty }
        let width = self.bounds.width - 53 - 4
        var y = ((self.bounds.height - 17 - CGFloat(visible.count) * 14) / 2).rounded()
        self.titleField.frame = NSRect(x: 53, y: y, width: width, height: 17)
        y += 17
        for line in visible {
            line.frame = NSRect(x: 53, y: y, width: width, height: 14)
            y += 14
        }
    }
    
    fileprivate func render(title: String? = nil, isActive: Bool, lines: [String]) {
        self.titleField.set(title ?? self.title)
        self.icon.isActive = isActive
        for (i, field) in self.lines.enumerated() {
            field.set(i < lines.count ? lines[i] : "")
            field.isHidden = field.stringValue.isEmpty
        }
        self.setAccessibilityValue(([title].compactMap { $0 } + lines).joined(separator: ", "))
        self.needsLayout = true
    }
    
    private func openMenu() {
        let menu = self.choices()
        guard !menu.items.isEmpty else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 14, y: self.bounds.maxY + 4), in: self)
        self.isHovered = false
    }
    
    override func mouseDown(with event: NSEvent) {
        self.openMenu()
    }
    
    override func accessibilityPerformPress() -> Bool {
        DispatchQueue.main.async { self.openMenu() }
        return true
    }
}

// A setting with a few modes, each one has a round button.
private class ModeTile: Tile {
    fileprivate struct Option {
        let id: String
        let title: String
        let symbol: String
        let color: NSColor
        let action: () -> Void
    }
    
    private let titleField = label(size: 13, weight: .semibold, color: .labelColor)
    private let modeField = label(size: 11, weight: .regular, color: PopupStyle.secondaryText)
    private let detailField = label(size: 11, weight: .regular, color: PopupStyle.secondaryText)
    private let buttons: [(id: String, view: CircleButton)]
    
    // what a click outside of the buttons does
    fileprivate var open: (() -> Void)? = nil {
        didSet {
            self.setAccessibilityElement(self.open != nil)
            self.setAccessibilityRole(.button)
            self.updateTrackingAreas()
        }
    }
    override var isInteractive: Bool { self.open != nil }
    
    init(_ title: String, _ options: [Option]) {
        self.buttons = options.map { option in
            let button = CircleButton("\(title): \(option.title)", symbol: option.symbol, color: option.color, isInner: true)
            button.toolTip = option.title
            button.handler = option.action
            button.setAccessibilityRole(.radioButton)
            return (option.id, button)
        }
        super.init(frame: .zero)
        self.titleField.stringValue = title
        ([self.titleField, self.modeField, self.detailField] + self.buttons.map { $0.view }).forEach { self.addSubview($0) }
        self.setAccessibilityLabel(title)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func layout() {
        super.layout()
        let size: CGFloat = 40
        var x = self.bounds.width - 14 - CGFloat(self.buttons.count) * size - CGFloat(self.buttons.count - 1) * 8
        let width = x - 18 - 6
        self.buttons.forEach {
            $0.view.frame = NSRect(x: x, y: (self.bounds.height - size) / 2, width: size, height: size)
            x += size + 8
        }
        self.titleField.frame = NSRect(x: 18, y: 9, width: width, height: 17)
        self.modeField.frame = NSRect(x: 18, y: 26, width: width, height: 14)
        self.detailField.frame = NSRect(x: 18, y: 40, width: width, height: 14)
    }
    
    fileprivate func render(_ id: String?, title: String, detail: String) {
        self.modeField.set(title)
        self.detailField.set(detail)
        self.buttons.forEach { $0.view.isActive = $0.id == id }
        self.setAccessibilityValue("\(title), \(detail)")
    }
    
    override func mouseDown(with event: NSEvent) {
        guard let open = self.open else { return super.mouseDown(with: event) }
        open()
    }
    
    override func accessibilityPerformPress() -> Bool {
        guard let open = self.open else { return false }
        DispatchQueue.main.async(execute: open)
        return true
    }
}

// The fan speed for every temperature. The points can be dragged, the red line is the minimum that protects the Mac.
private class CurveTile: Tile {
    private let titleField = label(size: 13, weight: .semibold, color: .labelColor)
    private let detailField = label(size: 11, weight: .regular, color: PopupStyle.secondaryText)
    private let button = CircleButton(localizedString("Curve and fan response"), symbol: "ellipsis", color: .systemBlue, isInner: true)
    
    fileprivate var changed: (FanCurve) -> Void = { _ in }
    fileprivate var choices: () -> NSMenu = { NSMenu() }
    fileprivate var curve: FanCurve = .balanced {
        didSet { if self.curve != oldValue { self.needsDisplay = true } }
    }
    private var selected: Int? = nil
    private var isUsed: Bool = false
    private var temperature: Double? = nil
    private var level: Double? = nil
    
    override init(frame: NSRect) {
        super.init(frame: frame)
        self.detailField.alignment = .right
        self.button.handler = { [weak self] in
            guard let self else { return }
            self.choices().popUp(positioning: nil, at: NSPoint(x: 0, y: self.button.bounds.maxY + 4), in: self.button)
        }
        [self.titleField, self.detailField, self.button].forEach { self.addSubview($0) }
        self.setAccessibilityElement(true)
        self.setAccessibilityRole(.group)
        self.setAccessibilityLabel(localizedString("Fan curve"))
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func layout() {
        super.layout()
        self.titleField.frame = NSRect(x: 18, y: 14, width: 130, height: 17)
        self.button.frame = NSRect(x: self.bounds.width - 14 - 24, y: 11, width: 24, height: 24)
        self.detailField.frame = NSRect(x: 148, y: 16, width: self.button.frame.minX - 148 - 8, height: 14)
    }
    
    fileprivate func render(_ curve: FanCurve, profile: PowerMode?, isUsed: Bool, temperature: Double?, level: Double?) {
        self.titleField.set(profile?.title ?? localizedString("Fan curve"))
        guard self.selected == nil else { return }
        self.curve = curve
        if self.isUsed != isUsed || self.temperature != temperature || self.level != level {
            self.isUsed = isUsed
            self.temperature = temperature
            self.level = level
            self.needsDisplay = true
        }
        self.detailField.set(temperature.map { "\(Self.degrees($0)) → \(level.map { "\(Int($0.rounded()))%" } ?? "macOS")" } ?? "")
        self.setAccessibilityValue(curve.points.map { "\(Self.degrees(Double($0.temperature))): \($0.level)%" }.joined(separator: ", "))
    }
    
    private static func degrees(_ value: Double) -> String {
        Kit.temperature(value).filter { $0.isNumber || $0 == "°" }
    }
    
    // MARK: - Chart
    
    private var chart: NSRect {
        NSRect(x: 48, y: 48, width: self.bounds.width - 48 - 22, height: self.bounds.height - 48 - 34)
    }
    
    private func position(_ temperature: Double, _ level: Double) -> NSPoint {
        let range = FanCurve.temperatures
        let x = (temperature - Double(range.lowerBound)) / Double(range.count - 1)
        return NSPoint(x: self.chart.minX + CGFloat(min(max(x, 0), 1)) * self.chart.width, y: self.chart.maxY - CGFloat(level / 100) * self.chart.height)
    }
    
    private func point(at position: NSPoint) -> FanCurve.Point {
        let range = FanCurve.temperatures
        let temperature = Double(range.lowerBound) + Double((position.x - self.chart.minX) / self.chart.width) * Double(range.count - 1)
        let level = Double((self.chart.maxY - position.y) / self.chart.height) * 100
        return FanCurve.Point(Int(min(max(temperature, 0), 200).rounded()), Int(min(max(level, 0), 100).rounded()))
    }
    
    override func draw(_ dirtyRect: NSRect) {
        let chart = self.chart
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular),
            .foregroundColor: PopupStyle.secondaryText
        ]
        for level in [0, 50, 100] {
            let y = self.position(0, Double(level)).y
            PopupStyle.track.setFill()
            NSRect(x: chart.minX, y: y.rounded() - 0.5, width: chart.width, height: 1).fill()
            let text = NSAttributedString(string: "\(level)%", attributes: attributes)
            text.draw(at: NSPoint(x: chart.minX - text.size().width - 6, y: y - text.size().height / 2))
        }
        for temperature in [40, 60, 80, 100] {
            let text = NSAttributedString(string: Self.degrees(Double(temperature)), attributes: attributes)
            text.draw(at: NSPoint(x: self.position(Double(temperature), 0).x - text.size().width / 2, y: chart.maxY + 6))
        }
        
        let minimum = NSBezierPath()
        minimum.move(to: self.position(80, 0))
        [80.0, 100.0].forEach { minimum.line(to: self.position($0, FanCurve.minimum(at: $0))) }
        minimum.line(to: self.position(100, 0))
        minimum.close()
        NSColor.systemRed.withAlphaComponent(0.18).setFill()
        minimum.fill()
        
        let points = self.curve.points.map { self.position(Double($0.temperature), Double($0.level)) }
        guard let first = points.first, let last = points.last else { return }
        let color: NSColor = self.isUsed ? .systemTeal : PopupStyle.secondaryText
        let line = NSBezierPath()
        line.move(to: NSPoint(x: chart.minX, y: first.y))
        points.forEach { line.line(to: $0) }
        line.line(to: NSPoint(x: chart.maxX, y: last.y))
        if let area = line.copy() as? NSBezierPath {
            area.line(to: NSPoint(x: chart.maxX, y: chart.maxY))
            area.line(to: NSPoint(x: chart.minX, y: chart.maxY))
            area.close()
            color.withAlphaComponent(0.16).setFill()
            area.fill()
        }
        color.setStroke()
        line.lineWidth = 2
        line.lineJoinStyle = .round
        line.stroke()
        
        if let temperature = self.temperature {
            let x = self.position(temperature, 0).x
            let now = NSBezierPath()
            now.move(to: NSPoint(x: x, y: chart.minY))
            now.line(to: NSPoint(x: x, y: chart.maxY))
            now.setLineDash([3, 3], count: 2, phase: 0)
            NSColor.labelColor.withAlphaComponent(0.5).setStroke()
            now.stroke()
            if let level = self.level {
                NSColor.systemOrange.setFill()
                let center = self.position(temperature, level)
                NSBezierPath(ovalIn: NSRect(x: center.x - 3.5, y: center.y - 3.5, width: 7, height: 7)).fill()
            }
        }
        
        for (i, point) in points.enumerated() {
            let radius: CGFloat = i == self.selected ? 7 : 5
            let dot = NSBezierPath(ovalIn: NSRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
            NSColor.white.setFill()
            dot.fill()
            color.setStroke()
            dot.lineWidth = 2
            dot.stroke()
        }
    }
    
    // MARK: - Dragging
    
    override func mouseDown(with event: NSEvent) {
        let location = self.convert(event.locationInWindow, from: nil)
        let distances = self.curve.points.enumerated().map { i, point -> (Int, CGFloat) in
            let position = self.position(Double(point.temperature), Double(point.level))
            return (i, hypot(position.x - location.x, position.y - location.y))
        }
        guard let nearest = distances.min(by: { $0.1 < $1.1 }), nearest.1 < 16 else { return }
        self.selected = nearest.0
        self.renderSelected()
    }
    
    override func mouseDragged(with event: NSEvent) {
        guard let index = self.selected else { return }
        self.curve.move(index, to: self.point(at: self.convert(event.locationInWindow, from: nil)))
        self.renderSelected()
    }
    
    override func mouseUp(with event: NSEvent) {
        guard self.selected != nil else { return }
        self.selected = nil
        self.needsDisplay = true
        self.changed(self.curve)
    }
    
    private func renderSelected() {
        guard let index = self.selected else { return }
        let point = self.curve.points[index]
        self.detailField.set("\(Self.degrees(Double(point.temperature))) → \(point.level)%")
        self.needsDisplay = true
    }
}

private class StatsTile: Tile {
    private let values = (0..<4).map { _ in label(size: 17, weight: .semibold, color: .labelColor) }
    private let names = (0..<4).map { _ in label(size: 11, weight: .regular, color: PopupStyle.secondaryText) }
    
    override init(frame: NSRect) {
        super.init(frame: frame)
        (self.values + self.names).forEach {
            $0.alignment = .center
            self.addSubview($0)
        }
        self.values.forEach { $0.stringValue = "–" }
        zip(self.names, ["CPU", "GPU", "RAM", localizedString("Power")]).forEach { $0.stringValue = $1 }
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func layout() {
        super.layout()
        let inset: CGFloat = 5
        let width = (self.bounds.width - inset * 2) / 2
        for i in 0..<4 {
            let x = inset + CGFloat(i % 2) * width
            let y: CGFloat = i < 2 ? 24 : 78
            self.values[i].frame = NSRect(x: x, y: y, width: width, height: 21)
            self.names[i].frame = NSRect(x: x, y: y + 22, width: width, height: 14)
        }
    }
    
    fileprivate func render(_ value: SystemSummary) {
        let percentage = { (value: Double?) -> String in value.map { "\(Int(($0 * 100).rounded()))%" } ?? "–" }
        let watts = { (value: Double) -> String in value < 10 ? String(format: "%.1f W", value) : "\(Int(value.rounded())) W" }
        self.values[0].set(percentage(value.cpu))
        self.values[1].set(percentage(value.gpu))
        self.values[2].set(percentage(value.ram))
        self.values[3].set((value.systemPower ?? value.cpuPower).map(watts) ?? "–")
        self.names[0].set(value.temperature.map { "CPU \(temperature($0).filter { $0.isNumber || $0 == "°" })" } ?? "CPU")
        self.toolTip = [
            value.cpuPower.map { "CPU: \(watts($0))" },
            value.ram.map { _ in "RAM: \(String(format: "%.1f GB", Double(value.usedMemory) / 1_073_741_824))" }
        ].compactMap { $0 }.joined(separator: "\n")
    }
}

private class SliderTile: Tile {
    private let titleField = label(size: 13, weight: .semibold, color: .labelColor)
    private let detailField = label(size: 11, weight: .regular, color: PopupStyle.secondaryText)
    private let icons: [NSImageView]
    private let slider = NSSlider()
    private let handler: (Float) -> Void
    private var lastChange: Date = .distantPast
    
    fileprivate let button: CircleButton?
    
    init(_ title: String, symbols: (String, String), button: CircleButton? = nil, handler: @escaping (Float) -> Void) {
        self.button = button
        self.handler = handler
        self.icons = [symbols.0, symbols.1].map {
            let view = NSImageView(image: iconFromSymbol(name: $0, scale: .medium))
            view.contentTintColor = .labelColor
            return view
        }
        super.init(frame: .zero)
        
        let cell = BarSliderCell()
        cell.minValue = 0
        cell.maxValue = 1
        cell.isContinuous = true
        self.slider.cell = cell
        self.slider.target = self
        self.slider.action = #selector(self.change)
        self.slider.focusRingType = .none
        self.slider.setAccessibilityLabel(title)
        
        self.titleField.stringValue = title
        self.detailField.alignment = .right
        self.addSubview(self.titleField)
        self.addSubview(self.detailField)
        self.addSubview(self.icons[0])
        self.addSubview(self.slider)
        self.addSubview(button ?? self.icons[1])
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func layout() {
        super.layout()
        let trailing: CGFloat = self.button == nil ? 20 : 26
        self.titleField.frame = NSRect(x: 16, y: 10, width: 120, height: 17)
        self.detailField.frame = NSRect(x: 136, y: 11, width: self.bounds.width - 136 - 18, height: 14)
        self.icons[0].frame = NSRect(x: 14, y: 32, width: 20, height: 20)
        self.icons[1].frame = NSRect(x: self.bounds.width - 34, y: 32, width: 20, height: 20)
        self.button?.frame = NSRect(x: self.bounds.width - 14 - trailing, y: 29, width: trailing, height: trailing)
        self.slider.frame = NSRect(x: 38, y: 32, width: self.bounds.width - 38 - 14 - trailing - 6, height: 20)
    }
    
    @objc private func change() {
        self.lastChange = Date()
        self.handler(self.slider.floatValue)
    }
    
    // The hardware fades to a new value, so a reading taken during a change would move the bar back.
    fileprivate func render(_ value: Float, isEnabled: Bool = true, detail: String = "") {
        self.detailField.set(detail)
        if self.slider.isEnabled != isEnabled {
            self.slider.isEnabled = isEnabled
            self.icons.forEach { $0.contentTintColor = isEnabled ? .labelColor : .tertiaryLabelColor }
        }
        guard Date().timeIntervalSince(self.lastChange) > 1, abs(self.slider.floatValue - value) > 0.004 else { return }
        self.slider.floatValue = value
    }
}

// A thin bar without a knob.
private class BarSliderCell: NSSliderCell {
    override var knobThickness: CGFloat { 0 }
    
    override func knobRect(flipped: Bool) -> NSRect {
        let bar = self.barRect(flipped: flipped)
        return NSRect(x: bar.minX + bar.width * CGFloat(self.doubleValue), y: bar.minY, width: 0, height: bar.height)
    }
    
    override func barRect(flipped: Bool) -> NSRect {
        guard let bounds = self.controlView?.bounds else { return .zero }
        return NSRect(x: 0, y: bounds.midY - 2, width: bounds.width, height: 4)
    }
    
    override func drawKnob(_ knobRect: NSRect) {}
    
    override func drawBar(inside rect: NSRect, flipped: Bool) {
        let bar = self.barRect(flipped: flipped)
        PopupStyle.track.setFill()
        NSBezierPath(roundedRect: bar, xRadius: 2, yRadius: 2).fill()
        guard self.doubleValue > 0 else { return }
        NSColor.labelColor.withAlphaComponent(self.isEnabled ? 1 : 0.3).setFill()
        NSBezierPath(roundedRect: NSRect(x: bar.minX, y: bar.minY, width: max(4, bar.width * CGFloat(self.doubleValue)), height: bar.height), xRadius: 2, yRadius: 2).fill()
    }
    
    override func startTracking(at startPoint: NSPoint, in controlView: NSView) -> Bool {
        self.track(startPoint, controlView)
        return true
    }
    
    override func continueTracking(last lastPoint: NSPoint, current currentPoint: NSPoint, in controlView: NSView) -> Bool {
        self.track(currentPoint, controlView)
        return true
    }
    
    private func track(_ point: NSPoint, _ view: NSView) {
        guard view.bounds.width > 0 else { return }
        self.doubleValue = Double(min(max(point.x / view.bounds.width, 0), 1))
        view.needsDisplay = true
    }
}

// MARK: - Buttons

// A round button: a separate tile, or an icon inside of another tile.
private class CircleButton: NSButton, PopupTile {
    private let symbol: NSImage?
    private let color: NSColor
    private let isInner: Bool
    fileprivate var hasSurface: Bool { !self.isInner }
    private var text: (value: String, detail: String)? = nil
    private var isHovered: Bool = false {
        didSet { if self.isHovered != oldValue { self.needsDisplay = true } }
    }
    
    fileprivate var handler: () -> Void = {}
    fileprivate var isActive: Bool = false {
        didSet {
            guard self.isActive != oldValue else { return }
            self.setAccessibilityValue(self.isActive)
            self.needsDisplay = true
        }
    }
    
    init(_ name: String, symbol: String? = nil, color: NSColor, isInner: Bool = false) {
        self.symbol = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        self.color = color
        self.isInner = isInner
        super.init(frame: .zero)
        self.title = ""
        self.isBordered = false
        self.focusRingType = .none
        self.setButtonType(.momentaryChange)
        self.target = self
        self.action = #selector(self.click)
        self.toolTip = name
        self.setAccessibilityLabel(name)
        if symbol != nil {
            self.setAccessibilityRole(.checkBox)
            self.setAccessibilityValue(false)
        }
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override var mouseDownCanMoveWindow: Bool { false }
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
    
    fileprivate func set(text: String, detail: String) {
        guard self.text?.value != text || self.text?.detail != detail else { return }
        self.text = (text, detail)
        self.setAccessibilityValue("\(text) \(detail)")
        self.needsDisplay = true
    }
    
    override func draw(_ dirtyRect: NSRect) {
        let isDark = self.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        // like in the Control Center: white with a colored icon in the dark appearance, the opposite in the light one
        let foreground: NSColor = self.isActive ? (isDark ? self.color : .white) : .labelColor
        let circle = NSBezierPath(ovalIn: self.bounds)
        if self.isActive || self.isInner {
            (self.isActive ? (isDark ? .white : self.color) : PopupStyle.badge).setFill()
            circle.fill()
        }
        if self.isHighlighted || self.isHovered {
            NSColor(white: isDark && !self.isActive ? 1 : 0, alpha: self.isHighlighted ? 0.15 : 0.07).setFill()
            circle.fill()
        }
        
        if let text = self.text {
            self.draw(text.value, size: 17, weight: .semibold, color: foreground, y: 15)
            self.draw(text.detail, size: 10, weight: .medium, color: PopupStyle.secondaryText, y: 35)
        } else if let symbol = self.symbol {
            let size = self.bounds.width * (self.isInner ? 0.46 : 0.36)
            let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .medium).applying(.init(paletteColors: [foreground]))
            guard let image = symbol.withSymbolConfiguration(configuration) else { return }
            image.draw(in: NSRect(
                x: self.bounds.midX - image.size.width / 2,
                y: self.bounds.midY - image.size.height / 2,
                width: image.size.width,
                height: image.size.height
            ), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
    
    private func draw(_ value: String, size: CGFloat, weight: NSFont.Weight, color: NSColor, y: CGFloat) {
        let text = NSAttributedString(string: value, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight),
            .foregroundColor: color
        ])
        text.draw(at: NSPoint(x: self.bounds.midX - text.size().width / 2, y: y))
    }
}
