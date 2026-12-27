//
//  SystemControls.swift
//  Stats
//
//  System settings that can be read and changed from the control panel.
//
//  Most of them have no public API, so the private frameworks are looked up at runtime. A setting that is
//  not available on this Mac is nil in the state and is not shown.
//

import Cocoa
import IOKit.ps
import IOKit.pwr_mgt
import Kit

internal enum PowerMode: Int {
    case automatic = 0
    case low = 1
    case high = 2
    
    var title: String {
        switch self {
        case .automatic: return localizedString("Automatic")
        case .low: return localizedString("Low Power")
        case .high: return localizedString("High Power")
        }
    }
}

internal struct BatteryState: Equatable {
    var level: Int
    var minutes: Int?
    var isCharging: Bool
}

internal struct ControlState: Equatable {
    var onBattery: Bool = false
    var battery: BatteryState? = nil
    var chargeLimits: [Int] = []
    var chargeLimit: Int? = nil
    
    var powerModes: [PowerMode] = []
    var powerMode: PowerMode? = nil
    
    var refreshRates: [Int] = []
    var refreshRate: Int? = nil
    var isRefreshRateAutomatic: Bool = false
    var brightness: Float? = nil
    
    var darkMode: Bool? = nil
    var nightShift: Bool? = nil
    var trueTone: Bool? = nil
    
    var keyboard: Float? = nil
    var isKeyboardAutomatic: Bool = false
    var isKeyboardSuppressed: Bool = false
}

@objc private protocol BlueLightClient {
    @objc(getBlueLightStatus:) func getStatus(_ status: UnsafeMutableRawPointer) -> Bool
    @objc(setEnabled:) func setEnabled(_ state: Bool) -> Bool
}

@objc private protocol TrueToneClient {
    func supported() -> Bool
    func available() -> Bool
    func enabled() -> Bool
    @objc(setEnabled:) func setEnabled(_ state: Bool) -> Bool
}

@objc private protocol KeyboardClient {
    func copyKeyboardBacklightIDs() -> NSArray?
    @objc(isKeyboardBuiltIn:) func isBuiltIn(_ id: UInt64) -> Bool
    @objc(brightnessForKeyboard:) func brightness(_ id: UInt64) -> Float
    @objc(setBrightness:forKeyboard:) func setBrightness(_ value: Float, _ id: UInt64) -> Bool
    @objc(isAutoBrightnessEnabledForKeyboard:) func isAutomatic(_ id: UInt64) -> Bool
    @objc(enableAutoBrightness:forKeyboard:) func setAutomatic(_ state: Bool, _ id: UInt64) -> Bool
    @objc(isBacklightSuppressedOnKeyboard:) func isSuppressed(_ id: UInt64) -> Bool
}

@objc private protocol ChargeClient {
    func isMCLSupported() -> Bool
    @objc(availableChargeLimitsWithError:) func limits(_ error: AutoreleasingUnsafeMutablePointer<NSError?>?) -> NSArray?
    @objc(getMCLLimitWithError:) func limit(_ error: AutoreleasingUnsafeMutablePointer<NSError?>?) -> UInt8
    @objc(setMCLLimit:error:) func setLimit(_ value: UInt8, _ error: AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool
}

internal final class SystemControls {
    static let shared = SystemControls()
    
    private typealias GetBrightness = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightness = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private typealias CopyPowerPreferences = @convention(c) () -> Unmanaged<CFDictionary>?
    private typealias SetDarkMode = @convention(c) (Int32) -> Void
    
    // Some of the calls are synchronous requests to system daemons, so none of them runs on the main queue.
    private let queue = DispatchQueue(label: "eu.exelban.Stats.SystemControls", qos: .userInitiated)
    
    private var copyPowerPreferences: CopyPowerPreferences? = nil
    private var blueLightClient: BlueLightClient? = nil
    private var trueToneClient: TrueToneClient? = nil
    private var keyboardClient: KeyboardClient? = nil
    private var keyboards: [UInt64] = []
    private var chargeClient: ChargeClient? = nil
    private var chargeLimits: [Int] = []
    private var powerModes: [PowerMode] = []
    private var getBrightness: GetBrightness? = nil
    private var setBrightness: SetBrightness? = nil
    private var setDarkMode: SetDarkMode? = nil
    private var isLoaded: Bool = false
    
    private var pendingLock = NSLock()
    private var pending: [String: Float] = [:]
    
    private var powerSource: CFRunLoopSource? = nil
    private var wasOnBattery: Bool? = nil
    
    private var automaticRefreshRate: Bool {
        get { Store.shared.bool(key: "ControlPanel_automaticRefreshRate", defaultValue: false) }
        set { Store.shared.set(key: "ControlPanel_automaticRefreshRate", value: newValue) }
    }
    
    // MARK: - State
    
    func read(_ completion: @escaping (ControlState) -> Void) {
        self.queue.async {
            self.load()
            let state = self.state()
            DispatchQueue.main.async { completion(state) }
        }
    }
    
    private func state() -> ControlState {
        var state = ControlState()
        state.onBattery = Self.isOnBattery
        state.battery = Self.battery
        
        if self.powerModes.count > 1, let mode = self.powerMode(onBattery: state.onBattery) {
            state.powerModes = self.powerModes
            state.powerMode = mode
        }
        
        if let client = self.chargeClient, !self.chargeLimits.isEmpty {
            var error: NSError? = nil
            let limit = Int(client.limit(&error))
            if error == nil {
                state.chargeLimits = self.chargeLimits
                state.chargeLimit = limit
            }
        }
        
        let display = Self.display
        let rates = Self.refreshRates(display)
        if let slow = rates.first, let fast = rates.last, slow != fast {
            state.refreshRates = [slow, fast]
            state.refreshRate = CGDisplayCopyDisplayMode(display).map { Int($0.refreshRate.rounded()) }
            state.isRefreshRateAutomatic = self.automaticRefreshRate
        }
        var brightness: Float = 0
        if let getBrightness = self.getBrightness, getBrightness(display, &brightness) == 0 {
            state.brightness = brightness
        }
        
        if self.setDarkMode != nil {
            state.darkMode = CFPreferencesCopyValue("AppleInterfaceStyle" as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? String == "Dark"
        }
        state.nightShift = self.nightShift
        if let client = self.trueToneClient, client.supported(), client.available() {
            state.trueTone = client.enabled()
        }
        
        if let client = self.keyboardClient, let id = self.keyboards.first {
            state.keyboard = client.brightness(id)
            state.isKeyboardAutomatic = client.isAutomatic(id)
            state.isKeyboardSuppressed = client.isSuppressed(id)
        }
        return state
    }
    
    private func load() {
        guard !self.isLoaded else { return }
        self.isLoaded = true
        
        func framework(_ name: String) -> UnsafeMutableRawPointer? {
            dlopen("/System/Library/PrivateFrameworks/\(name).framework/\(name)", RTLD_LAZY)
        }
        func instance(_ name: String, _ selectors: [String]) -> NSObject? {
            guard let type = NSClassFromString(name) as? NSObject.Type,
                  selectors.allSatisfy({ type.instancesRespond(to: NSSelectorFromString($0)) }) else { return nil }
            return type.init()
        }
        
        if let handle = framework("DisplayServices"),
           let get = dlsym(handle, "DisplayServicesGetBrightness"), let set = dlsym(handle, "DisplayServicesSetBrightness") {
            self.getBrightness = unsafeBitCast(get, to: GetBrightness.self)
            self.setBrightness = unsafeBitCast(set, to: SetBrightness.self)
        }
        if let handle = framework("SkyLight"), let set = dlsym(handle, "SLSSetAppearanceThemeLegacy") {
            self.setDarkMode = unsafeBitCast(set, to: SetDarkMode.self)
        }
        
        if framework("CoreBrightness") != nil {
            if let client = instance("CBBlueLightClient", ["getBlueLightStatus:", "setEnabled:"]) {
                self.blueLightClient = unsafeBitCast(client, to: BlueLightClient.self)
            }
            if let client = instance("CBTrueToneClient", ["supported", "available", "enabled", "setEnabled:"]) {
                self.trueToneClient = unsafeBitCast(client, to: TrueToneClient.self)
            }
            if let object = instance("KeyboardBrightnessClient", [
                "copyKeyboardBacklightIDs", "isKeyboardBuiltIn:", "brightnessForKeyboard:", "setBrightness:forKeyboard:",
                "isAutoBrightnessEnabledForKeyboard:", "enableAutoBrightness:forKeyboard:", "isBacklightSuppressedOnKeyboard:"
            ]) {
                let client = unsafeBitCast(object, to: KeyboardClient.self)
                self.keyboardClient = client
                self.keyboards = (client.copyKeyboardBacklightIDs() as? [NSNumber] ?? []).map { $0.uint64Value }.filter { client.isBuiltIn($0) }
            }
        }
        
        if framework("PowerUI") != nil, let type = NSClassFromString("PowerUISmartChargeClient") as? NSObject.Type,
           ["isMCLSupported", "availableChargeLimitsWithError:", "getMCLLimitWithError:", "setMCLLimit:error:"].allSatisfy({ type.instancesRespond(to: NSSelectorFromString($0)) }),
           type.instancesRespond(to: NSSelectorFromString("initWithClientName:")),
           let object = (type as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue()
            .perform(NSSelectorFromString("initWithClientName:"), with: "eu.exelban.Stats")?.takeUnretainedValue() {
            let client = unsafeBitCast(object, to: ChargeClient.self)
            if client.isMCLSupported() {
                self.chargeClient = client
                self.chargeLimits = (client.limits(nil) as? [NSNumber] ?? []).map { $0.intValue }.sorted()
            }
        }
        
        if let copy = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "IOPMCopyPMPreferences") { // RTLD_DEFAULT
            self.copyPowerPreferences = unsafeBitCast(copy, to: CopyPowerPreferences.self)
            let capabilities = Self.run("/usr/bin/pmset", ["-g", "cap"]) ?? ""
            if capabilities.contains("lowpowermode") {
                self.powerModes = [.low, .automatic]
            }
            if capabilities.contains("highpowermode") {
                self.powerModes.append(.high)
            }
        }
    }
    
    // MARK: - Actions
    
    // The mode that macOS uses, whoever has set it. There is one for the battery and one for the power adapter, so it
    // also changes when the adapter is connected. _PMLowPowerMode is not usable here, it reports high as automatic.
    private func powerMode(onBattery: Bool) -> PowerMode? {
        guard let preferences = self.copyPowerPreferences?()?.takeRetainedValue() as? [String: Any],
              let source = preferences[onBattery ? kIOPMBatteryPowerKey : kIOPMACPowerKey] as? [String: Any],
              let value = source["LowPowerMode"] as? Int else { return nil }
        return PowerMode(rawValue: value)
    }
    
    // must not be used on the main queue
    var currentPowerMode: PowerMode? {
        self.queue.sync {
            self.load()
            return self.powerModes.count > 1 ? self.powerMode(onBattery: Self.isOnBattery) : nil
        }
    }
    
    // macOS lets only its own processes change the power mode, everyone else needs root. The first change asks for
    // an administrator password and adds a sudo rule, so the following ones do not ask again.
    func setPowerMode(_ mode: PowerMode, completion: @escaping () -> Void) {
        self.queue.async {
            self.load()
            if self.applyPowerMode(mode) {
                DispatchQueue.main.async(execute: completion)
                return
            }
            // the password dialog can stay open for a long time and must not hold the queue
            DispatchQueue.global(qos: .userInitiated).async {
                Self.runAsAdministrator(
                    PowerModeRule.install,
                    prompt: localizedString("Stats wants to change the power mode. You only have to allow this once.")
                )
                self.queue.async {
                    if PowerModeRule.isInstalled, !self.applyPowerMode(mode) {
                        error("failed to change the power mode to \(mode)")
                    }
                    DispatchQueue.main.async(execute: completion)
                }
            }
        }
    }
    
    // The power source and the mode are read right before the change, both could have changed outside of the app.
    private func applyPowerMode(_ mode: PowerMode) -> Bool {
        let onBattery = Self.isOnBattery
        if self.powerMode(onBattery: onBattery) == mode { return true }
        let key = self.powerModes.contains(.high) ? "powermode" : "lowpowermode"
        guard Self.run("/usr/bin/sudo", ["-n", PowerModeRule.pmset, onBattery ? "-b" : "-c", key, "\(mode.rawValue)"]) != nil else { return false }
        return self.powerMode(onBattery: onBattery) == mode
    }
    
    static var hasPowerModeRule: Bool { PowerModeRule.isInstalled }
    
    func setPowerModeRule(_ state: Bool, completion: @escaping () -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            Self.runAsAdministrator(
                state ? PowerModeRule.install : PowerModeRule.remove,
                prompt: state ?
                    localizedString("Stats wants to change the power mode without asking for a password.") :
                    localizedString("Stats wants to remove its permission to change the power mode.")
            )
            DispatchQueue.main.async(execute: completion)
        }
    }
    
    static func runAsAdministrator(_ command: String, prompt: String) {
        let quote = { (text: String) -> String in
            "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        _ = self.run("/usr/bin/osascript", ["-e", "do shell script \(quote(command)) with prompt \(quote(prompt)) with administrator privileges"])
    }
    
    func setChargeLimit(_ value: Int, completion: @escaping () -> Void) {
        self.perform(completion) {
            guard self.chargeLimits.contains(value) else { return }
            var err: NSError? = nil
            if self.chargeClient?.setLimit(UInt8(value), &err) != true {
                error("failed to set the charge limit: \(err?.localizedDescription ?? "unknown error")")
            }
        }
    }
    
    // nil means the slowest rate on battery and the fastest one on a power adapter
    func setRefreshRate(_ value: Int?, completion: @escaping () -> Void) {
        self.perform(completion) {
            self.automaticRefreshRate = value == nil
            if let value {
                Self.applyRefreshRate(value)
            } else {
                self.applyAutomaticRefreshRate()
            }
        }
    }
    
    func setDarkMode(_ state: Bool, completion: @escaping () -> Void) {
        self.perform(completion) { self.setDarkMode?(state ? 1 : 0) }
    }
    
    func setNightShift(_ state: Bool, completion: @escaping () -> Void) {
        self.perform(completion) { _ = self.blueLightClient?.setEnabled(state) }
    }
    
    func setTrueTone(_ state: Bool, completion: @escaping () -> Void) {
        self.perform(completion) { _ = self.trueToneClient?.setEnabled(state) }
    }
    
    func setKeyboardAutomatic(_ state: Bool, completion: @escaping () -> Void) {
        self.perform(completion) { self.keyboards.forEach { _ = self.keyboardClient?.setAutomatic(state, $0) } }
    }
    
    func setBrightness(_ value: Float) {
        self.slide("display", value) { _ = self.setBrightness?(Self.display, $0) }
    }
    
    func setKeyboardBrightness(_ value: Float) {
        self.slide("keyboard", value) { value in
            self.keyboards.forEach { _ = self.keyboardClient?.setBrightness(value, $0) }
        }
    }
    
    private func perform(_ completion: @escaping () -> Void, _ action: @escaping () -> Void) {
        self.queue.async {
            self.load()
            action()
            DispatchQueue.main.async(execute: completion)
        }
    }
    
    // A slider sends more values than the hardware can follow, only the last one matters.
    private func slide(_ key: String, _ value: Float, _ action: @escaping (Float) -> Void) {
        self.pendingLock.lock()
        let isScheduled = self.pending[key] != nil
        self.pending[key] = min(max(value, 0), 1)
        self.pendingLock.unlock()
        guard !isScheduled else { return }
        
        self.queue.async {
            self.load()
            self.pendingLock.lock()
            let last = self.pending.removeValue(forKey: key)
            self.pendingLock.unlock()
            if let last { action(last) }
        }
    }
    
    private var nightShift: Bool? {
        guard let client = self.blueLightClient else { return nil }
        // struct { BOOL active, enabled, sunSchedulePermitted; int mode; int schedule[4]; uint64_t disableFlags; BOOL available; }
        let status = UnsafeMutableRawPointer.allocate(byteCount: 128, alignment: 16)
        defer { status.deallocate() }
        status.initializeMemory(as: UInt8.self, repeating: 0, count: 128)
        guard client.getStatus(status), status.load(fromByteOffset: 32, as: UInt8.self) != 0 else { return nil }
        return status.load(fromByteOffset: 1, as: UInt8.self) != 0
    }
    
    // MARK: - Display
    
    private static var display: CGDirectDisplayID {
        var list = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &list, &count) == .success else { return CGMainDisplayID() }
        return list.prefix(Int(count)).first(where: { CGDisplayIsBuiltin($0) != 0 }) ?? CGMainDisplayID()
    }
    
    // modes that differ from the current one only by the refresh rate
    private static func modes(_ display: CGDirectDisplayID) -> [CGDisplayMode] {
        guard let current = CGDisplayCopyDisplayMode(display) else { return [] }
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        return (CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode] ?? []).filter {
            $0.isUsableForDesktopGUI() && $0.width == current.width && $0.height == current.height && $0.pixelWidth == current.pixelWidth
        }
    }
    
    // 60 Hz and the fastest rate, slower rates are made for video
    private static func refreshRates(_ display: CGDirectDisplayID) -> [Int] {
        Set(self.modes(display).map { Int($0.refreshRate.rounded()) }).filter { $0 >= 60 }.sorted()
    }
    
    private static func applyRefreshRate(_ value: Int) {
        let display = self.display
        guard let current = CGDisplayCopyDisplayMode(display), Int(current.refreshRate.rounded()) != value else { return }
        // 59.94 Hz rounds to 60 as well
        guard let mode = self.modes(display).min(by: { abs($0.refreshRate - Double(value)) < abs($1.refreshRate - Double(value)) }) else { return }
        
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success else { return }
        guard CGConfigureDisplayWithDisplayMode(config, display, mode, nil) == .success else {
            CGCancelDisplayConfiguration(config)
            return
        }
        CGCompleteDisplayConfiguration(config, .permanently)
    }
    
    private func applyAutomaticRefreshRate() {
        let rates = Self.refreshRates(Self.display)
        guard let slow = rates.first, let fast = rates.last, slow != fast else { return }
        Self.applyRefreshRate(Self.isOnBattery ? slow : fast)
    }
    
    // MARK: - Power source
    
    func observePowerSource() {
        guard self.powerSource == nil else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            Unmanaged<SystemControls>.fromOpaque(context).takeUnretainedValue().powerSourceChanged()
        }, context)?.takeRetainedValue() else { return }
        self.powerSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        self.powerSourceChanged()
    }
    
    func stopObservingPowerSource() {
        guard let source = self.powerSource else { return }
        CFRunLoopSourceInvalidate(source)
        self.powerSource = nil
        self.queue.async { self.wasOnBattery = nil }
    }
    
    private func powerSourceChanged() {
        self.queue.async {
            // the notification is also sent for every change of the battery level
            let onBattery = Self.isOnBattery
            guard onBattery != self.wasOnBattery else { return }
            self.wasOnBattery = onBattery
            if self.automaticRefreshRate {
                self.applyAutomaticRefreshRate()
            }
        }
    }
    
    private static var isOnBattery: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return false }
        return type == kIOPMBatteryPowerKey
    }
    
    private static var battery: BatteryState? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for item in list {
            guard let source = IOPSGetPowerSourceDescription(info, item)?.takeUnretainedValue() as? [String: Any],
                  source[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = source[kIOPSCurrentCapacityKey] as? Int, let max = source[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            let isCharging = source[kIOPSIsChargingKey] as? Bool ?? false
            let minutes = source[isCharging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? Int ?? 0
            return BatteryState(level: current * 100 / max, minutes: minutes > 0 ? minutes : nil, isCharging: isCharging)
        }
        return nil
    }
    
    static func run(_ path: String, _ arguments: [String]) -> String? {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = arguments
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

// Lets the current user run pmset as root, only with the arguments that select a power mode.
internal enum PowerModeRule {
    static let pmset = "/usr/bin/pmset"
    
    // sudo skips the files that have a dot in the name
    private static let directory = "/etc/sudoers.d"
    private static let path = "\(directory)/stats_power_mode_\(getuid())"
    
    static var isInstalled: Bool { FileManager.default.fileExists(atPath: self.path) }
    
    static var content: String {
        let commands = ["-b", "-c"].flatMap { source in
            ["powermode 0", "powermode 1", "powermode 2", "lowpowermode 0", "lowpowermode 1"].map { "\(self.pmset) \(source) \($0)" }
        }
        return "#\(getuid()) ALL=(root) NOPASSWD: \(commands.joined(separator: ", "))"
    }
    
    // A broken file in this directory can disable sudo, so it is validated before it gets its final name.
    static var install: String { self.install(in: self.directory, path: self.path) }
    
    static func install(in directory: String, path: String) -> String {
        "/bin/mkdir -p '\(directory)' && t=$(/usr/bin/mktemp '\(directory)/.stats.XXXXXX') && " +
        "/usr/bin/printf '%s\\n' '\(self.content)' > \"$t\" && /bin/chmod 0440 \"$t\" && " +
        "/usr/sbin/visudo -cqf \"$t\" && /bin/mv -f \"$t\" '\(path)' || /bin/rm -f \"$t\""
    }
    
    static var remove: String { "/bin/rm -f '\(self.path)'" }
}

// Prevents the idle sleep of the system. The display can still turn off, and closing the lid still sleeps.
internal final class KeepAwake {
    static let shared = KeepAwake()
    
    private var assertion: IOPMAssertionID? = nil
    private var timer: Timer? = nil
    
    private(set) var hours: Int? = nil // 0 is without a limit
    private(set) var end: Date? = nil
    var isActive: Bool { self.assertion != nil }
    var callback: () -> Void = {}
    
    func start(hours: Int) {
        self.release()
        
        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Stats: keep awake" as CFString,
            &id
        )
        if result == kIOReturnSuccess {
            self.assertion = id
            self.hours = hours
            if hours > 0 {
                let end = Date().addingTimeInterval(TimeInterval(hours) * 3600)
                let timer = Timer(fire: end, interval: 0, repeats: false) { [weak self] _ in self?.stop() }
                RunLoop.main.add(timer, forMode: .common)
                self.end = end
                self.timer = timer
            }
        } else {
            error("failed to create the keep awake assertion: \(result)")
        }
        self.callback()
    }
    
    func stop() {
        self.release()
        self.callback()
    }
    
    private func release() {
        if let assertion = self.assertion {
            IOPMAssertionRelease(assertion)
        }
        self.timer?.invalidate()
        self.timer = nil
        self.assertion = nil
        self.hours = nil
        self.end = nil
    }
}
