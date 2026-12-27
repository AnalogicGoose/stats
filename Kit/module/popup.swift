//
//  popup.swift
//  Kit
//
//  Created by Serhiy Mytrovtsiy on 11/04/2020.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2020 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa

public final class PopupCache<T> {
    public var value: T?
    public var initialized: Bool = false
    
    public init() {}
    
    public func apply(_ value: T, visible: Bool, render: (T) -> Void) {
        self.value = value
        if visible || !self.initialized {
            render(value)
            self.initialized = true
        }
    }
    
    public func replay(render: (T) -> Void) {
        if let v = self.value { render(v) }
    }
}

public protocol Popup_p: NSView {
    var keyboardShortcut: [UInt16] { get }
    var sizeCallback: ((NSSize) -> Void)? { get set }
    
    func settings() -> NSView?
    
    func appear()
    func disappear()
    func setKeyboardShortcut(_ binding: [UInt16])
}

open class PopupWrapper: NSStackView, Popup_p {
    public var title: String
    public var contentLoaded: Bool = false
    public var keyboardShortcut: [UInt16] = []
    open var sizeCallback: ((NSSize) -> Void)? = nil
    
    public init(_ typ: ModuleType, frame: NSRect) {
        self.title = typ.stringValue
        self.keyboardShortcut = Store.shared.array(key: "\(typ.stringValue)_popup_keyboardShortcut", defaultValue: []) as? [UInt16] ?? []
        
        super.init(frame: frame)
    }
    
    required public init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    // build popup content before measuring the window
    public final func prepareForDisplay() {
        guard !self.contentLoaded else { return }
        self.contentLoaded = true
        self.loadContent()
        self.layoutSubtreeIfNeeded()
        self.appear()
        self.sizeCallback?(self.frame.size)
    }
    
    // release popup controls while keeping cached readings
    public final func releaseContent() {
        guard self.contentLoaded else { return }
        self.contentLoaded = false
        self.arrangedSubviews.forEach { self.removeArrangedSubview($0) }
        self.subviews.forEach { $0.removeFromSuperview() }
        self.unloadContent()
    }
    
    // distance between the edge of a tile and the content, zero when the popup lays out its tiles itself
    open var padding: CGFloat { Constants.Popup.cardPadding }
    open var hasActivityMonitor: Bool { true }
    
    // true when every arranged view is a row and a title starts a new section
    open var sectionsAreRows: Bool { false }
    
    private func verticalPadding(_ view: NSView?) -> CGFloat {
        view == nil || view is PopupTileGroup ? 0 : Constants.Popup.cardPadding * 2/3
    }
    
    // Leave room for the tiles behind the sections. Popups with their own spacing are not divided into tiles.
    private func arrangeSections() {
        guard self.spacing == 0 else { return }
        let views = self.arrangedSubviews.filter { !$0.isHidden }
        self.edgeInsets.top = self.verticalPadding(views.first)
        self.edgeInsets.bottom = self.verticalPadding(views.last)
        for (i, view) in views.enumerated() {
            var gap: CGFloat = 0
            if i + 1 < views.count && (!self.sectionsAreRows || views[i + 1] is SectionTitle || view is PopupTileGroup) {
                gap = self.verticalPadding(view) + Constants.Popup.cardSpacing + self.verticalPadding(views[i + 1])
            }
            self.setCustomSpacing(gap, after: view)
        }
    }
    
    // the tiles of this popup in the coordinates of the canvas
    internal func surfaces(in canvas: NSView) -> [PopupSurface] {
        guard self.spacing == 0 else { return PopupSurface.collect(in: self, relativeTo: canvas) }
        var tiles: [PopupSurface] = []
        var cards: [NSRect] = []
        var isOpen = false
        for view in self.arrangedSubviews where !view.isHidden && view.frame.height > 0 {
            if view is PopupTileGroup {
                tiles += PopupSurface.collect(in: view, relativeTo: canvas)
                isOpen = false
            } else if self.sectionsAreRows, isOpen, !(view is SectionTitle), let last = cards.last {
                cards[cards.count - 1] = last.union(view.frame)
            } else {
                cards.append(view.frame)
                isOpen = true
            }
        }
        return tiles + cards.map {
            let frame = $0.insetBy(dx: -self.padding, dy: -Constants.Popup.cardPadding * 2/3)
            return PopupSurface(frame: self.convert(frame, to: canvas), radius: min(frame.height / 2, Constants.Popup.cardRadius))
        }
    }
    
    open override func layout() {
        super.layout()
        self.updateSurfaces()
    }
    
    open func loadContent() {}
    open func unloadContent() {}
    
    open func settings() -> NSView? { return nil }
    open func appear() {}
    open func disappear() {}
    
    open func setKeyboardShortcut(_ binding: [UInt16]) {
        self.keyboardShortcut = binding
        Store.shared.set(key: "\(self.title)_popup_keyboardShortcut", value: binding)
    }
    
    public func resizeToFitContent() {
        self.arrangeSections()
        let translatesAutoresizingMask = self.translatesAutoresizingMaskIntoConstraints
        self.translatesAutoresizingMaskIntoConstraints = false
        let h = self.fittingSize.height
        let resized = self.frame.size.height != h
        if resized {
            self.setFrameSize(NSSize(width: self.frame.width, height: h))
        }
        self.translatesAutoresizingMaskIntoConstraints = translatesAutoresizingMask
        if resized {
            self.sizeCallback?(self.frame.size)
        }
    }
    
    public func addSection(_ view: NSView, at index: Int? = nil) {
        self.insertArrangedSubview(view, at: index ?? self.arrangedSubviews.count)
        view.widthAnchor.constraint(equalTo: self.widthAnchor).isActive = true
    }
    
    public func apply<T>(_ value: T, to cache: PopupCache<T>, render: @escaping (T) -> Void) {
        DispatchQueue.main.async {
            if !self.contentLoaded {
                cache.value = value
                return
            }
            cache.apply(value, visible: self.window?.isVisible ?? false, render: render)
        }
    }
    
    public func replay<T>(_ cache: PopupCache<T>, render: (T) -> Void) {
        cache.replay(render: render)
    }
}

public class PopupWindow: NSPanel, NSWindowDelegate {
    private let viewController: PopupViewController
    internal var locked: Bool = false {
        didSet {
            self.viewController.setCloseButton(self.locked)
        }
    }
    internal var openedBy: widget_t? = nil
    
    public init(title: String, module: ModuleType, view: Popup_p?, visibilityCallback: @escaping (_ state: Bool) -> Void) {
        self.viewController = PopupViewController(module: module)
        self.viewController.setup(title: title, view: view)
        
        super.init(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: self.viewController.view.frame.width,
                height: self.viewController.view.frame.height
            ),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        
        self.viewController.visibilityCallback = { [weak self] state in
            if !state {
                self?.locked = false
            }
            visibilityCallback(state)
        }
        
        self.title = title
        self.titleVisibility = .hidden
        self.contentViewController = self.viewController
        self.titlebarAppearsTransparent = true
        self.animationBehavior = .none
        self.hidesOnDeactivate = false
        self.collectionBehavior = .moveToActiveSpace
        self.isMovableByWindowBackground = true
        self.setIsVisible(false)
        self.delegate = self
    }
    
    public func show(at origin: NSPoint) {
        self.setFrameOrigin(origin)
        self.locked = false
        self.orderFrontRegardless()
        self.makeKey()
    }
    
    public func windowWillMove(_ notification: Notification) {
        self.locked = true
    }
    
    public func windowDidResignKey(_ notification: Notification) {
        self.dismissIfUnlocked()
    }
    
    public override func cancelOperation(_ sender: Any?) {
        self.setIsVisible(false)
    }
    
    public func dismissIfUnlocked() {
        guard !self.locked else { return }
        
        self.setIsVisible(false)
    }
}

internal class PopupViewController: NSViewController {
    fileprivate var visibilityCallback: (_ state: Bool) -> Void = {_ in }
    private var popup: PopupView
    
    public init(module: ModuleType) {
        self.popup = PopupView(frame: NSRect(
            x: 0,
            y: 0,
            width: Constants.Popup.width + (Constants.Popup.inset * 2),
            height: Constants.Popup.height+Constants.Popup.headerHeight
        ), module: module)
        super.init(nibName: nil, bundle: nil)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func loadView() {
        self.view = self.popup
    }
    
    override func viewWillAppear() {
        super.viewWillAppear()
        
        self.popup.appear()
        self.visibilityCallback(true)
        NotificationCenter.default.post(name: .popupVisibilityChanged, object: nil, userInfo: ["state": true])
    }
    
    override func viewWillDisappear() {
        super.viewWillDisappear()
        
        self.popup.disappear()
        self.visibilityCallback(false)
        NotificationCenter.default.post(name: .popupVisibilityChanged, object: nil, userInfo: ["state": false])
    }
    
    fileprivate func setup(title: String, view: Popup_p?) {
        self.title = title
        self.popup.setTitle(title)
        self.popup.setView(view)
    }
    
    fileprivate func setCloseButton(_ state: Bool) {
        self.popup.setCloseButton(state)
    }
}

internal class PopupView: NSView {
    private let module: ModuleType
    private var title: String = ""
    private var view: Popup_p? = nil
    private var isCloseAction: Bool = false
    
    private let canvas = PopupCanvas()
    private let body = NSScrollView()
    
    override var intrinsicContentSize: CGSize {
        return CGSize(width: self.frame.width, height: self.frame.height)
    }
    private var windowHeight: CGFloat?
    private var containerHeight: CGFloat?
    
    init(frame: NSRect, module: ModuleType) {
        self.module = module
        super.init(frame: frame)
        
        self.windowHeight = NSScreen.main?.visibleFrame.height
        
        self.body.drawsBackground = false
        // the transparent title bar of the window lies over the first tiles
        self.body.automaticallyAdjustsContentInsets = false
        self.body.translatesAutoresizingMaskIntoConstraints = true
        self.body.borderType = .noBorder
        self.body.hasVerticalScroller = true
        self.body.hasHorizontalScroller = false
        self.body.autohidesScrollers = true
        self.body.horizontalScrollElasticity = .none
        self.body.documentView = self.canvas
        self.addSubview(self.body)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        self.updateBackground()
    }
    
    // Glass tiles float over the desktop. A solid popup is one opaque window: a clear window is blended
    // with everything below it even under a solid view.
    private func updateBackground() {
        let translucent = PopupStyle.isGlass
        self.canvas.translucent = translucent
        guard let window = self.window else { return }
        window.backgroundColor = translucent ? .clear : PopupStyle.page
        window.hasShadow = !translucent
    }
    
    fileprivate func setView(_ view: Popup_p?) {
        self.view = view
        if let view {
            self.canvas.setContent(view)
            view.sizeCallback = { [weak self] _ in
                self?.canvas.resize()
                self?.recalculateHeight()
            }
        }
        self.updateFooter()
        self.canvas.resize()
        
        let (size, isScrollVisible) = self.fit(self.canvas.frame.size)
        self.setFrameSize(size)
        self.resizeBody(size, scrollVisible: isScrollVisible)
    }
    
    fileprivate func setTitle(_ newTitle: String) {
        self.title = newTitle
    }
    
    fileprivate func setCloseButton(_ state: Bool) {
        guard state != self.isCloseAction else { return }
        self.isCloseAction = state
        self.updateFooter()
        self.canvas.resize()
    }
    
    internal func appear() {
        self.updateBackground()
        self.view?.appear()
        
        if NSScreen.main?.visibleFrame.height != self.windowHeight {
            self.recalculateHeight()
        }
        self.canvas.scroll(NSPoint(x: 0, y: self.canvas.bounds.size.height))
    }
    internal func disappear() {
        self.view?.disappear()
        (self.view as? PopupWrapper)?.releaseContent()
    }
    
    // MARK: - Size
    
    private func fit(_ content: NSSize) -> (NSSize, Bool) {
        var size = content
        var isScrollVisible = false
        self.windowHeight = NSScreen.main?.visibleFrame.height // for height recalculate when appear/disappear
        self.containerHeight = content.height // for scroll diff calculation
        if let screen = NSScreen.main?.visibleFrame.size {
            if size.height > screen.height {
                size.height = screen.height - Constants.Widget.height
                isScrollVisible = true
            }
            size.width = min(size.width, screen.width)
        }
        return (size, isScrollVisible)
    }
    
    private func recalculateHeight() {
        let previous = self.containerHeight ?? 0
        let (size, isScrollVisible) = self.fit(self.canvas.frame.size)
        self.window?.setContentSize(size)
        self.resizeBody(size, scrollVisible: isScrollVisible)
        
        let diff = previous - self.canvas.frame.height
        self.canvas.scroll(NSPoint(x: 0, y: self.body.documentVisibleRect.origin.y - (diff < 0 ? diff : 0)))
    }
    
    private func resizeBody(_ windowSize: NSSize, scrollVisible: Bool) {
        let offset: CGFloat = scrollVisible ? 20 : 0
        let isRTL = self.body.userInterfaceLayoutDirection == .rightToLeft
        self.body.frame = NSRect(x: isRTL ? -offset : 0, y: 0, width: windowSize.width + offset, height: windowSize.height)
    }
    
    // MARK: - Footer
    
    private func updateFooter() {
        var items: [(title: String, action: () -> Void)] = []
        if self.isCloseAction {
            items.append((localizedString("Close"), { [weak self] in self?.window?.setIsVisible(false) }))
        } else if self.module == .clock {
            items.append((localizedString("Calendar"), { [weak self] in self?.openCalendar() }))
        } else if self.module == .remote {
            items.append(("System Stats", { [weak self] in self?.openSystemStats() }))
        } else if (self.view as? PopupWrapper)?.hasActivityMonitor != false {
            items.append((localizedString("Activity Monitor"), { [weak self] in self?.openActivityMonitor() }))
        }
        items.append((localizedString("Settings"), { [weak self] in self?.openSettings() }))
        self.canvas.footer.set(items)
    }
    
    private func openActivityMonitor() {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") else { return }
        if let tab = self.module.activityMonitorTab {
            UserDefaults(suiteName: "com.apple.ActivityMonitor")?.set(tab, forKey: "SelectedTab")
        }
        (self.window as? PopupWindow)?.dismissIfUnlocked()
        NSWorkspace.shared.open([], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }
    
    private func openCalendar() {
        (self.window as? PopupWindow)?.dismissIfUnlocked()
        NSWorkspace.shared.open(
            [], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Calendar.app"), configuration: NSWorkspace.OpenConfiguration()
        )
    }
    
    private func openSystemStats() {
        guard let url = URL(string: "https://app.system-stats.com") else { return }
        (self.window as? PopupWindow)?.dismissIfUnlocked()
        NSWorkspace.shared.open(url)
    }
    
    private func openSettings() {
        (self.window as? PopupWindow)?.dismissIfUnlocked()
        NotificationCenter.default.post(name: .toggleSettings, object: nil, userInfo: ["module": self.title])
    }
}

// Holds the popup content and the footer, and draws the tiles behind them.
internal class PopupCanvas: NSView {
    private weak var content: Popup_p? = nil
    private let tiles = PopupSurfacesView()
    
    internal let footer = PopupFooter()
    internal var translucent: Bool = false {
        didSet { self.redrawSurfaces() }
    }
    
    private var padding: CGFloat { (self.content as? PopupWrapper)?.padding ?? Constants.Popup.cardPadding }
    
    init() {
        super.init(frame: .zero)
        self.tiles.autoresizingMask = [.width, .height]
        self.addSubview(self.tiles)
        self.addSubview(self.footer)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    fileprivate func setContent(_ view: Popup_p) {
        self.content = view
        self.addSubview(view)
        if !view.translatesAutoresizingMaskIntoConstraints {
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: self.leadingAnchor, constant: Constants.Popup.inset + self.padding),
                view.topAnchor.constraint(equalTo: self.topAnchor, constant: Constants.Popup.inset)
            ])
        }
    }
    
    fileprivate func resize() {
        guard let content = self.content else { return }
        let inset = Constants.Popup.inset
        let bottom = inset + PopupFooter.height + 14
        self.setFrameSize(NSSize(
            width: content.frame.width + (self.padding + inset) * 2,
            height: bottom + content.frame.height + inset
        ))
        self.footer.setFrameOrigin(NSPoint(x: ((self.frame.width - self.footer.frame.width) / 2).rounded(), y: inset))
        content.setFrameOrigin(NSPoint(x: inset + self.padding, y: bottom))
        self.redrawSurfaces()
    }
    
    internal func redrawSurfaces() {
        let content = (self.content as? PopupWrapper)?.surfaces(in: self) ?? []
        self.tiles.update(content + PopupSurface.collect(in: self.footer, relativeTo: self), translucent: self.translucent)
    }
}
