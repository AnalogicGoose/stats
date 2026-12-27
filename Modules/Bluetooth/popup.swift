//
//  popup.swift
//  Bluetooth
//
//  Created by Serhiy Mytrovtsiy on 22/06/2021.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2021 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import Kit

internal class Popup: PopupWrapper {
    private var emptyView: EmptyView? = nil
    private let cache = PopupCache<[BLEDevice]>()
    
    public init() {
        super.init(ModuleType.bluetooth, frame: NSRect(x: 0, y: 0, width: Constants.Popup.width, height: 30))
        
        self.orientation = .vertical
        self.spacing = 0
    }
    
    public override func loadContent() {
        self.emptyView = EmptyView(height: 30, isHidden: false, msg: localizedString("No Bluetooth devices are available"))
        self.render(self.cache.value ?? [])
    }
    
    public override func unloadContent() {
        self.emptyView = nil
    }
    
    public override func appear() {
        self.replay(self.cache, render: self.render)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    internal func batteryCallback(_ list: [BLEDevice]) {
        self.apply(list, to: self.cache, render: self.render)
    }
    
    private func render(_ list: [BLEDevice]) {
        guard let emptyView = self.emptyView else { return }
        defer {
            if list.isEmpty && emptyView.superview == nil {
                self.addArrangedSubview(emptyView)
            } else if !list.isEmpty && emptyView.superview != nil {
                emptyView.removeFromSuperview()
            }
            self.resizeToFitContent()
        }
        
        let views = self.subviews.filter{ $0 is BLEView }.map{ $0 as! BLEView }
        views.filter{ v in !list.contains(where: { $0.address == v.address }) }.forEach { (v: BLEView) in
            v.removeFromSuperview()
        }
        
        list.reversed().forEach { (ble: BLEDevice) in
            if let view = self.subviews.filter({ $0 is BLEView }).map({ $0 as! BLEView }).first(where: { $0.address == ble.address }) {
                view.update(ble.batteryLevel)
            } else {
                self.addArrangedSubview(BLEView(
                    width: self.frame.width,
                    address: ble.address,
                    name: ble.name,
                    batteryLevel: ble.batteryLevel
                ))
            }
        }
    }
}

internal class BLEView: NSStackView {
    public var address: String
    
    open override var intrinsicContentSize: CGSize {
        return CGSize(width: self.bounds.width, height: self.bounds.height)
    }
    
    private var levels: [NSTextField] = []
    
    public init(width: CGFloat, address: String, name: String, batteryLevel: [KeyValue_t]) {
        self.address = address
        
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 30))
        
        self.orientation = .horizontal
        self.alignment = .centerY
        self.spacing = 0
        
        let badge = NSImageView()
        badge.image = NSImage(systemSymbolName: Self.symbol(name), accessibilityDescription: nil)
        badge.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        badge.widthAnchor.constraint(equalToConstant: 26).isActive = true
        self.addArrangedSubview(badge)
        self.setCustomSpacing(Constants.Popup.margins, after: badge)
        
        let nameView: NSTextField = TextView(frame: NSRect(x: 0, y: 0, width: 0, height: 16))
        nameView.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        nameView.stringValue = name
        nameView.toolTip = address
        
        self.addArrangedSubview(nameView)
        self.addArrangedSubview(NSView())
        
        batteryLevel.forEach { (pair: KeyValue_t) in
            self.addLevel(pair)
        }
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private static func symbol(_ name: String) -> String {
        let name = name.lowercased()
        let symbols = [
            ("airpods max", "airpodsmax"), ("airpods pro", "airpodspro"), ("airpods", "airpods"), ("keyboard", "keyboard"), ("mouse", "magicmouse"),
            ("trackpad", "rectangle"), ("pencil", "pencil"), ("watch", "applewatch"), ("iphone", "iphone"), ("ipad", "ipad"), ("controller", "gamecontroller")
        ]
        return symbols.first(where: { name.contains($0.0) })?.1 ?? "headphones"
    }
    
    public func update(_ batteryLevel: [KeyValue_t]) {
        self.levels.filter{ v in !batteryLevel.contains(where: { $0.key == v.identifier?.rawValue }) }.forEach { (v: NSView) in
            v.removeFromSuperview()
        }
        self.levels = self.levels.filter{ v in batteryLevel.contains(where: { $0.key == v.identifier?.rawValue }) }
        
        batteryLevel.forEach { (pair: KeyValue_t) in
            if let view = self.levels.first(where: { $0.identifier?.rawValue == pair.key }) {
                view.stringValue = "\(pair.value)%"
                if let additional = pair.additional as? String {
                    view.toolTip = "\(pair.key) - \(additional)"
                } else {
                    view.toolTip = pair.key
                }
            } else {
                self.addLevel(pair)
            }
        }
    }
    
    private func addLevel(_ pair: KeyValue_t) {
        let valueView: NSTextField = TextView(frame: NSRect(x: 0, y: 0, width: 0, height: 13))
        valueView.identifier = NSUserInterfaceItemIdentifier(rawValue: pair.key)
        valueView.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        valueView.stringValue = "\(pair.value)%"
        if let additional = pair.additional as? String {
            valueView.toolTip = "\(pair.key) - \(additional)"
        } else {
            valueView.toolTip = pair.key
        }
        self.addArrangedSubview(valueView)
        self.levels.append(valueView)
    }
}
