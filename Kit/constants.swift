//
//  constants.swift
//  Kit
//
//  Created by Serhiy Mytrovtsiy on 15/04/2020.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2020 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa

public struct Popup_c_s {
    public let width: CGFloat = 268
    public let height: CGFloat = 300
    public let margins: CGFloat = 8
    public let spacing: CGFloat = 2
    public let headerHeight: CGFloat = 42
    public let separatorHeight: CGFloat = 30
    public let radius: CGFloat = 6
    public let processHeight: CGFloat = 22
    public let dashboardHeight: CGFloat = 128
    public let cardRadius: CGFloat = 26
    public let cardPadding: CGFloat = 12
    public let cardSpacing: CGFloat = 12
    // distance between the window edge and the tiles, leaves room for the shadow of the glass
    public let inset: CGFloat = 12
}

public struct Settings_c_s {
    public let width: CGFloat = 540
    public let height: CGFloat = 480
    public let margin: CGFloat = 10
}

public struct Widget_c_s {
    public let width: CGFloat = 32
    public var height: CGFloat {
        get {
            let systemHeight = NSApplication.shared.mainMenu?.menuBarHeight
            return (systemHeight == 0 ? 22 : systemHeight) ?? 22
        }
    }
    public var margin: CGPoint {
        get { CGPoint(x: 0, y: 2) }
    }
    public let spacing: CGFloat = 2
}

public struct Constants {
    public static let Popup: Popup_c_s = Popup_c_s()
    public static let Settings: Settings_c_s = Settings_c_s()
    public static let Widget: Widget_c_s = Widget_c_s()
    
    public static let defaultProcessIcon = NSWorkspace.shared.icon(forFile: "/bin/bash")
}

// Neutral surfaces without a color accent, so the only strong colors are the ones that identify data.
public struct PopupStyle {
    public static let page = Self.dynamic(light: NSColor(white: 0.91, alpha: 1), dark: .black)
    public static let card = Self.dynamic(light: .white, dark: NSColor(white: 0.125, alpha: 1))
    public static let edge = Self.dynamic(light: NSColor(white: 0, alpha: 0.10), dark: NSColor(white: 1, alpha: 0.30))
    public static let side = Self.dynamic(light: NSColor(white: 0, alpha: 0.05), dark: NSColor(white: 1, alpha: 0.07))
    // drawn over the blur on the systems without glass
    public static let shade = Self.dynamic(light: NSColor(white: 1, alpha: 0.35), dark: NSColor(white: 0, alpha: 0.30))
    public static let badge = Self.dynamic(light: NSColor(white: 0, alpha: 0.10), dark: NSColor(white: 1, alpha: 0.20))
    public static let hover = Self.dynamic(light: NSColor(white: 0, alpha: 0.05), dark: NSColor(white: 1, alpha: 0.08))
    // The settings window is not made of glass, so the shade follows the Liquid Glass setting of macOS: 0 is clear, 1 is tinted.
    public static let glassTintKey = "NSGlassTintAmount"
    public static var windowShade: NSColor {
        let tint = CGFloat(min(max(UserDefaults.standard.object(forKey: Self.glassTintKey) as? Double ?? 0.5, 0), 1))
        return Self.dynamic(light: NSColor(white: 1, alpha: 0.25 + 0.45 * tint), dark: NSColor(white: 0, alpha: 0.30 + 0.40 * tint))
    }
    // a group of settings
    public static let section = Self.dynamic(light: NSColor(white: 1, alpha: 0.55), dark: NSColor(white: 1, alpha: 0.07))
    public static let secondaryText = Self.dynamic(light: NSColor(white: 0, alpha: 0.65), dark: NSColor(white: 1, alpha: 0.78))
    public static let track = NSColor.labelColor.withAlphaComponent(0.1)
    
    // Glass is drawn again every time something behind it changes, a solid popup is not.
    public static var translucent: Bool {
        Store.shared.bool(key: "popup_translucency", defaultValue: true)
    }
    // translucent, unless the system asks for solid windows
    public static var isGlass: Bool {
        self.translucent && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }
    // Every animation makes the window server compose the popup at the display refresh rate.
    public static var animations: Bool {
        Store.shared.bool(key: "chart_animations", defaultValue: false)
    }
    
    private static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }
    }
}

public enum ModuleType: Int {
    case CPU
    case RAM
    case GPU
    case disk
    case sensors
    case network
    case battery
    case bluetooth
    case clock
    case remote
    
    case combined
    
    public var stringValue: String {
        switch self {
        case .CPU: return "CPU"
        case .RAM: return "RAM"
        case .GPU: return "GPU"
        case .disk: return "Disk"
        case .sensors: return "Sensors"
        case .network: return "Network"
        case .battery: return "Battery"
        case .bluetooth: return "Bluetooth"
        case .clock: return "Clock"
        case .remote: return "Remote"
        case .combined: return ""
        }
    }
    
    public var activityMonitorTab: Int? {
        switch self {
        case .CPU: return 0
        case .RAM: return 1
        case .disk: return 3
        case .network: return 4
        case .battery: return 2
        default: return nil
        }
    }
}
