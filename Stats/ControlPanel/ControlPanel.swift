//
//  ControlPanel.swift
//  Stats
//
//  Menu bar item with a summary of the system and the settings that are changed most often.
//

import Cocoa
import Kit
import CPU

internal struct SystemSummary {
    var cpu: Double? = nil
    var gpu: Double? = nil
    var ram: Double? = nil
    var usedMemory: Int64 = 0
    var temperature: Double? = nil
    var cpuPower: Double? = nil
    var systemPower: Double? = nil
    var fans: [Double] = []
}

// Reads only while the panel is open and does not depend on the enabled modules.
internal final class SystemSummaryReader {
    private let queue = DispatchQueue(label: "eu.exelban.Stats.SystemSummary", qos: .userInitiated)
    private var ticks: host_cpu_load_info? = nil
    private var temperature: Double? = nil
    private var power: Double? = nil
    
    private lazy var temperatureReader = TemperatureReader(.combined) { [weak self] in self?.temperature = $0 }
    private lazy var powerReader = PowerReader(.combined) { [weak self] in self?.power = $0 }
    
    // The CPU usage and power are measured between two readings.
    func reset() {
        self.queue.async {
            self.ticks = Self.cpuTicks()
            self.power = nil
            self.powerReader.read()
        }
    }
    
    func read(_ completion: @escaping (SystemSummary) -> Void) {
        self.queue.async {
            var value = SystemSummary()
            value.cpu = self.cpuUsage()
            value.gpu = Self.gpuUsage()
            if let memory = Self.memory() {
                value.usedMemory = memory.used
                value.ram = Double(memory.used) / Double(memory.total)
            }
            
            self.temperature = nil
            self.temperatureReader.read()
            value.temperature = self.temperature
            self.powerReader.read()
            value.cpuPower = self.power
            if let power = SMC.shared.getValue("PSTR"), power > 0 {
                value.systemPower = power
            }
            if let count = SMC.shared.getValue("FNum"), count > 0 {
                // a fan that does not spin has no value
                value.fans = (0..<Int(count)).map { SMC.shared.getValue("F\($0)Ac") ?? 0 }
            }
            DispatchQueue.main.async { completion(value) }
        }
    }
    
    private func cpuUsage() -> Double? {
        guard let current = Self.cpuTicks() else { return nil }
        defer { self.ticks = current }
        guard let previous = self.ticks else { return nil }
        let user = Double(current.cpu_ticks.0 &- previous.cpu_ticks.0) + Double(current.cpu_ticks.3 &- previous.cpu_ticks.3)
        let system = Double(current.cpu_ticks.1 &- previous.cpu_ticks.1)
        let idle = Double(current.cpu_ticks.2 &- previous.cpu_ticks.2)
        let total = user + system + idle
        return total > 0 ? (user + system) / total : nil
    }
    
    private static func cpuTicks() -> host_cpu_load_info? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(machHostPort, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info : nil
    }
    
    private static func gpuUsage() -> Double? {
        (fetchIOService("IOAccelerator") ?? []).compactMap { service -> Double? in
            guard let stats = service["PerformanceStatistics"] as? [String: Any],
                  let value = stats["Device Utilization %"] as? Int ?? stats["GPU Activity(%)"] as? Int else { return nil }
            return Double(min(max(value, 0), 100)) / 100
        }.max()
    }
    
    // the same formula as in the RAM module
    private static func memory() -> (used: Int64, total: Int64)? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(machHostPort, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let used = Int64(stats.active_count) + Int64(stats.inactive_count) + Int64(stats.speculative_count) + Int64(stats.wire_count)
            + Int64(stats.compressor_page_count) - Int64(stats.purgeable_count) - Int64(stats.external_page_count)
        return (max(used, 0) * Int64(vm_kernel_page_size), Int64(ProcessInfo.processInfo.physicalMemory))
    }
}

internal extension Notification.Name {
    static let toggleControlPanel = Notification.Name("toggleControlPanel")
}

internal class ControlPanel: NSObject {
    static let title = "Control panel"
    
    static var isEnabled: Bool {
        get { Store.shared.bool(key: "ControlPanel_state", defaultValue: true) }
        set { Store.shared.set(key: "ControlPanel_state", value: newValue) }
    }
    
    private var menuBarItem: NSStatusItem? = nil
    private var popup: PopupWindow? = nil
    private let view = ControlPanelView()
    
    override init() {
        super.init()
        KeepAwake.shared.callback = { [weak self] in
            self?.updateIcon()
            self?.view.update()
        }
        self.update()
        NotificationCenter.default.addObserver(self, selector: #selector(self.update), name: .toggleControlPanel, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.update), name: .pause, object: nil)
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
    }
    
    @objc private func update() {
        if Self.isEnabled && !Store.shared.bool(key: "pause", defaultValue: false) {
            self.enable()
        } else {
            self.disable()
        }
    }
    
    private func enable() {
        guard self.menuBarItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = "ControlPanel"
        item.button?.target = self
        item.button?.action = #selector(self.togglePopup)
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        self.menuBarItem = item
        self.updateIcon()
        SystemControls.shared.observePowerSource()
        FanControl.shared.start()
        self.view.preload()
    }
    
    private func disable() {
        self.popup?.setIsVisible(false)
        if let item = self.menuBarItem {
            NSStatusBar.system.removeStatusItem(item)
        }
        self.menuBarItem = nil
        KeepAwake.shared.stop()
        SystemControls.shared.stopObservingPowerSource()
        FanControl.shared.stop()
    }
    
    // The icon shows that the Mac is kept awake, otherwise it is easy to forget.
    private func updateIcon() {
        let isAwake = KeepAwake.shared.isActive
        let image = iconFromSymbol(name: isAwake ? "cup.and.saucer.fill" : "slider.horizontal.3", scale: .large)
        image.isTemplate = true
        let title = isAwake ? "\(localizedString(Self.title)) (\(localizedString("Keep awake")))" : localizedString(Self.title)
        self.menuBarItem?.button?.image = image
        self.menuBarItem?.button?.toolTip = title
        self.menuBarItem?.button?.setAccessibilityLabel(title)
    }
    
    @objc private func togglePopup() {
        guard let anchor = self.menuBarItem?.button?.window else { return }
        
        if let popup = self.popup, popup.isVisible, popup.occlusionState.contains(.visible) {
            popup.setIsVisible(false)
            return
        }
        
        let popup = self.popup ?? PopupWindow(title: Self.title, module: .combined, view: self.view) { _ in }
        self.popup = popup
        self.view.prepareForDisplay()
        popup.contentView?.invalidateIntrinsicContentSize()
        
        let size = popup.contentView?.intrinsicContentSize ?? popup.frame.size
        var x = anchor.frame.midX - size.width / 2
        let center = NSPoint(x: anchor.frame.midX, y: anchor.frame.midY)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.main {
            x = max(min(x, screen.frame.maxX - size.width - 3), screen.frame.minX + 3)
        }
        popup.show(at: NSPoint(x: x, y: anchor.frame.minY - size.height - 3))
    }
}
