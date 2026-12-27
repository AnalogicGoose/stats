//
//  tiles.swift
//  Kit
//
//  The surfaces of a popup: separate tiles on a grid of square cells, like in the Control Center.
//

import Cocoa

public enum PopupGrid {
    public static let columns = 4
    public static let cell: CGFloat = 64
    public static let gap: CGFloat = 12
    public static let width: CGFloat = Self.length(4)
    
    public static func length(_ cells: Int) -> CGFloat {
        CGFloat(cells) * self.cell + CGFloat(cells - 1) * self.gap
    }
}

// A view with a surface of its own. It is drawn by the popup, because glass is much cheaper when all
// surfaces of a window share one effect.
public protocol PopupTile: NSView {
    var tileRadius: CGFloat { get }
    var hasSurface: Bool { get }
}

public extension PopupTile {
    var tileRadius: CGFloat { min(self.bounds.height / 2, 32) }
    var hasSurface: Bool { true }
}

// A section made of tiles, instead of a section that is one tile.
public protocol PopupTileGroup: NSView {}

internal struct PopupSurface: Equatable {
    let frame: NSRect
    let radius: CGFloat
    
    static func collect(in view: NSView, relativeTo root: NSView) -> [PopupSurface] {
        view.subviews.flatMap { subview -> [PopupSurface] in
            guard !subview.isHidden else { return [] }
            if let tile = subview as? PopupTile, tile.hasSurface, !tile.bounds.isEmpty {
                return [PopupSurface(frame: tile.convert(tile.bounds, to: root), radius: tile.tileRadius)]
            }
            return self.collect(in: subview, relativeTo: root)
        }
    }
}

// MARK: - Surfaces

internal class PopupSurfacesView: NSView {
    private var surfaces: [PopupSurface] = []
    private var tiles: [NSView] = []
    private var area: NSView? = nil
    private var isTranslucent: Bool? = nil
    
    internal func update(_ surfaces: [PopupSurface], translucent: Bool) {
        if self.isTranslucent != translucent {
            self.isTranslucent = translucent
            self.surfaces = []
            self.tiles = []
            self.subviews.forEach { $0.removeFromSuperview() }
            self.area = self.makeArea(translucent)
        }
        guard self.surfaces != surfaces, let area = self.area else { return }
        self.surfaces = surfaces
        
        while self.tiles.count > surfaces.count {
            self.tiles.removeLast().removeFromSuperview()
        }
        while self.tiles.count < surfaces.count {
            let tile = self.makeTile(translucent)
            area.addSubview(tile)
            self.tiles.append(tile)
        }
        for (tile, surface) in zip(self.tiles, surfaces) {
            tile.frame = surface.frame
            self.setRadius(surface.radius, of: tile)
        }
    }
    
    private func makeArea(_ translucent: Bool) -> NSView {
        let area = NSView(frame: self.bounds)
        area.autoresizingMask = [.width, .height]
        if translucent, #available(macOS 26.0, *) {
            let container = NSGlassEffectContainerView(frame: self.bounds)
            container.autoresizingMask = [.width, .height]
            // tiles closer than this distance are merged into one shape
            container.spacing = 0
            container.contentView = area
            self.addSubview(container)
        } else {
            self.addSubview(area)
        }
        return area
    }
    
    private func makeTile(_ translucent: Bool) -> NSView {
        guard translucent else { return SolidTile() }
        if #available(macOS 26.0, *) {
            // follows the Liquid Glass setting of macOS, so nothing is drawn over it
            return NSGlassEffectView()
        }
        let effect = NSVisualEffectView()
        effect.blendingMode = .behindWindow
        effect.material = .hudWindow
        effect.state = .active
        let shade = ShadeView()
        shade.autoresizingMask = [.width, .height]
        effect.addSubview(shade)
        return effect
    }
    
    private func setRadius(_ radius: CGFloat, of tile: NSView) {
        if #available(macOS 26.0, *), let glass = tile as? NSGlassEffectView {
            glass.cornerRadius = radius
        } else if let effect = tile as? NSVisualEffectView {
            effect.maskImage = Self.mask(radius)
        }
        tile.needsDisplay = true
    }
    
    private static func mask(_ radius: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: radius * 2 + 1, height: radius * 2 + 1), flipped: false) {
            NSColor.black.setFill()
            NSBezierPath(roundedRect: $0, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

// Keeps the text readable over any wallpaper on the systems without glass.
private class ShadeView: NSView {
    init() {
        super.init(frame: .zero)
        self.wantsLayer = true
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override var wantsUpdateLayer: Bool { true }
    
    override func updateLayer() {
        self.layer?.backgroundColor = PopupStyle.shade.cgColor
    }
}

private class SolidTile: NSView {
    init() {
        super.init(frame: .zero)
        self.wantsLayer = true
        self.layerContentsRedrawPolicy = .duringViewResize
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func draw(_ dirtyRect: NSRect) {
        let rect = self.bounds
        let radius = min(rect.height / 2, 32)
        PopupStyle.card.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        
        // the light on the edge: strong at the top and the bottom, weak at the sides
        let ring = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        ring.append(NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: radius - 1, yRadius: radius - 1))
        ring.windingRule = .evenOdd
        let (edge, side) = (PopupStyle.edge, PopupStyle.side)
        NSGradient(colorsAndLocations: (edge, 0), (side, 0.35), (side, 0.65), (edge, 1))?.draw(in: ring, angle: 90)
    }
}

// MARK: - Dashboard

// The first section of a popup: a large tile with the main reading and small ones with the details.
// The number of the visible details decides their shape, so there are no empty cells.
public class PopupDashboard: NSView, PopupTileGroup {
    private let gauge: GaugeTile?
    private let details: [PopupDashboardDetailsRow]
    
    public override var isFlipped: Bool { true }
    
    public init(gauge: NSView? = nil, inset: CGFloat = 14, details: [PopupDashboardDetailsRow]) {
        self.gauge = gauge.map { GaugeTile($0, inset: inset) }
        self.details = details
        let height = PopupGrid.length(gauge == nil ? 1 : 2)
        super.init(frame: NSRect(x: 0, y: 0, width: Constants.Popup.width, height: height))
        self.heightAnchor.constraint(equalToConstant: height).isActive = true
        if let gauge = self.gauge {
            self.addSubview(gauge)
        }
        details.forEach { self.addSubview($0) }
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public override func layout() {
        super.layout()
        let origin = (self.bounds.width - PopupGrid.width) / 2
        let step = PopupGrid.cell + PopupGrid.gap
        let visible = self.details.filter { !$0.isHidden }
        
        self.gauge?.frame = NSRect(x: origin, y: 0, width: PopupGrid.length(visible.isEmpty ? 4 : 2), height: PopupGrid.length(2))
        
        let columns = self.gauge == nil ? 4 : 2
        let rows = self.gauge == nil ? 1 : 2
        let x = origin + (self.gauge == nil ? 0 : 2 * step)
        // every pill takes the place of two circles
        let pills = max(0, min(visible.count, columns * rows - visible.count))
        var (column, row) = (0, 0)
        for (i, view) in visible.prefix(columns * rows).enumerated() {
            let isSingle = visible.count == 1
            let width = isSingle ? columns : i < pills ? 2 : 1
            view.isPill = width > 1
            view.frame = NSRect(
                x: x + CGFloat(column) * step,
                y: CGFloat(row) * step,
                width: PopupGrid.length(width),
                height: PopupGrid.length(isSingle ? rows : 1)
            )
            column += width
            if column >= columns {
                column = 0
                row += 1
            }
        }
        self.updateSurfaces()
    }
}

public extension NSView {
    // Has to be called when tiles are moved without a change of the popup size.
    func updateSurfaces() {
        var view = self.superview
        while let current = view {
            if let canvas = current as? PopupCanvas {
                canvas.redrawSurfaces()
                return
            }
            view = current.superview
        }
    }
}

private class GaugeTile: NSView, PopupTile {
    private let content: NSView
    private let inset: CGFloat
    
    init(_ content: NSView, inset: CGFloat) {
        self.content = content
        self.inset = inset
        super.init(frame: .zero)
        content.translatesAutoresizingMaskIntoConstraints = true
        self.addSubview(content)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func layout() {
        super.layout()
        var frame = self.bounds.insetBy(dx: self.inset, dy: self.inset)
        if self.content is NSStackView {
            let height = min(self.content.fittingSize.height, frame.height)
            frame = NSRect(x: frame.minX, y: (self.bounds.height - height) / 2, width: frame.width, height: height)
        }
        self.content.frame = frame
    }
}

public class PopupDashboardDetailsRow: NSView, PopupTile {
    public let valueView: NSTextField
    
    fileprivate var isPill: Bool = false {
        didSet { if self.isPill != oldValue { self.needsLayout = true } }
    }
    
    private let title: String
    private let iconView: NSImageView?
    private let badge = BadgeView()
    private let titleView = NSTextField(labelWithString: "")
    private let numberView = NSTextField(labelWithString: "")
    private let unitView = NSTextField(labelWithString: "")
    
    public override var isFlipped: Bool { true }
    public override var isHidden: Bool {
        didSet {
            guard self.isHidden != oldValue else { return }
            self.superview?.needsLayout = true
        }
    }
    
    public init(icon: String? = nil, title: String? = nil, dafaultValue: String = "") {
        let value = ObservedField(labelWithString: dafaultValue)
        self.valueView = value
        self.title = title ?? ""
        self.iconView = icon.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }.map { NSImageView(image: $0) }
        super.init(frame: .zero)
        
        value.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        self.titleView.stringValue = self.title
        self.titleView.font = .systemFont(ofSize: 11)
        self.titleView.textColor = PopupStyle.secondaryText
        self.unitView.textColor = PopupStyle.secondaryText
        self.unitView.font = .systemFont(ofSize: 9.5, weight: .medium)
        [self.numberView, self.unitView].forEach { $0.alignment = .center }
        [value, self.titleView, self.numberView, self.unitView].forEach { $0.lineBreakMode = .byTruncatingTail }
        self.iconView?.contentTintColor = .labelColor
        
        ([self.badge, self.iconView, value, self.titleView, self.numberView, self.unitView] as [NSView?]).compactMap { $0 }.forEach { self.addSubview($0) }
        
        value.callback = { [weak self] in self?.update() }
        self.setAccessibilityElement(true)
        self.setAccessibilityRole(.staticText)
        self.setAccessibilityLabel(self.title)
        self.update()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    // Splits "1.69 GHz", there is no space for both parts on one line of a circle.
    private func update() {
        let value = self.valueView.stringValue
        var number = String(value.prefix(while: { $0.isNumber || ".,-".contains($0) }))
        var unit = value.dropFirst(number.count).trimmingCharacters(in: .whitespaces)
        if number.isEmpty || unit.isEmpty || unit.contains(where: { $0.isNumber || $0 == "°" || $0 == "%" }) {
            (number, unit) = (value, "")
        }
        
        self.toolTip = "\(self.title): \(value)"
        self.setAccessibilityValue(value)
        guard self.numberView.stringValue != number || self.unitView.stringValue != unit else { return }
        self.numberView.font = .monospacedDigitSystemFont(ofSize: number.count > 6 ? 10.5 : number.count > 5 ? 11.5 : 14, weight: .semibold)
        self.numberView.stringValue = number
        self.unitView.stringValue = unit
        self.needsLayout = true
    }
    
    public override func layout() {
        super.layout()
        [self.badge, self.valueView, self.titleView].forEach { $0.isHidden = !self.isPill }
        self.numberView.isHidden = self.isPill
        self.unitView.isHidden = self.isPill || self.unitView.stringValue.isEmpty
        
        let (width, height) = (self.bounds.width, self.bounds.height)
        self.iconView?.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: self.isPill ? 15 : 11, weight: .medium)
        if self.isPill {
            self.badge.frame = NSRect(x: 13, y: (height - 36) / 2, width: 36, height: 36)
            self.iconView?.frame = self.badge.frame
            let y = ((height - 31) / 2).rounded()
            self.valueView.frame = NSRect(x: 53, y: y, width: width - 53 - 6, height: 17)
            self.titleView.frame = NSRect(x: 53, y: y + 17, width: width - 53 - 6, height: 14)
        } else {
            let hasUnit = !self.unitView.stringValue.isEmpty
            self.iconView?.frame = NSRect(x: (width - 20) / 2, y: hasUnit ? 7 : 11, width: 20, height: 16)
            self.numberView.frame = NSRect(x: 4, y: hasUnit ? 23 : 28, width: width - 8, height: 18)
            self.unitView.frame = NSRect(x: 8, y: 40, width: width - 16, height: 13)
        }
    }
}

private class BadgeView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        PopupStyle.badge.setFill()
        NSBezierPath(ovalIn: self.bounds).fill()
    }
}

private class ObservedField: NSTextField {
    fileprivate var callback: () -> Void = {}
    
    override var stringValue: String {
        didSet { if self.stringValue != oldValue { self.callback() } }
    }
}

// MARK: - Footer

internal class PopupFooter: NSView, PopupTileGroup {
    internal static let height: CGFloat = 24
    
    private let spacing: CGFloat = 8
    private var buttons: [PopupFooterButton] { self.subviews.compactMap { $0 as? PopupFooterButton } }
    
    internal func set(_ items: [(title: String, action: () -> Void)]) {
        self.subviews.forEach { $0.removeFromSuperview() }
        var x: CGFloat = 0
        items.forEach {
            let button = PopupFooterButton($0.title, action: $0.action)
            button.setFrameOrigin(NSPoint(x: x, y: 0))
            x = button.frame.maxX + self.spacing
            self.addSubview(button)
        }
        self.setFrameSize(NSSize(width: max(0, x - self.spacing), height: Self.height))
    }
}

private class PopupFooterButton: NSButton, PopupTile {
    private let handler: () -> Void
    private var isHovered: Bool = false {
        didSet { self.needsDisplay = true }
    }
    
    init(_ title: String, action: @escaping () -> Void) {
        self.handler = action
        super.init(frame: .zero)
        self.isBordered = false
        self.focusRingType = .none
        self.setButtonType(.momentaryChange)
        self.target = self
        self.action = #selector(self.click)
        self.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: PopupStyle.secondaryText
        ])
        self.setFrameSize(NSSize(width: ceil(self.attributedTitle.size().width) + 24, height: PopupFooter.height))
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override var mouseDownCanMoveWindow: Bool { false }
    
    @objc private func click() {
        self.handler()
    }
    
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        self.trackingAreas.forEach { self.removeTrackingArea($0) }
        self.addTrackingArea(NSTrackingArea(rect: self.bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil))
    }
    
    override func mouseEntered(with event: NSEvent) { self.isHovered = true }
    override func mouseExited(with event: NSEvent) { self.isHovered = false }
    
    override func draw(_ dirtyRect: NSRect) {
        if self.isHovered || self.isHighlighted {
            PopupStyle.hover.setFill()
            NSBezierPath(roundedRect: self.bounds, xRadius: self.bounds.height / 2, yRadius: self.bounds.height / 2).fill()
        }
        let size = self.attributedTitle.size()
        self.attributedTitle.draw(at: NSPoint(x: self.bounds.midX - size.width / 2, y: self.bounds.midY - size.height / 2))
    }
}
