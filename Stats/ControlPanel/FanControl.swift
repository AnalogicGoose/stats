//
//  FanControl.swift
//  Stats
//
//  Runs the fan server of the smc tool as root and selects the fan curve that belongs to the current power mode.
//

import Cocoa
import Kit
import CPU

internal enum FanMode: String {
    case automatic
    case curve
    case full
    
    var title: String {
        switch self {
        case .automatic: return localizedString("Automatic")
        case .curve: return localizedString("Custom curve")
        case .full: return localizedString("Full speed")
        }
    }
}

internal struct FanStatus {
    var hasFailed: Bool = false
    var temperature: Double? = nil
    var level: Double? = nil // nil when macOS controls the fans
    
    // "status ok 62 35 3200,3400"
    init?(_ line: String) {
        let parts = line.split(separator: " ")
        guard parts.count >= 4, parts[0] == "status" else { return nil }
        self.hasFailed = parts[1] != "ok"
        self.temperature = Double(parts[2])
        self.level = Double(parts[3])
    }
}

internal final class FanControl {
    static let shared = FanControl()
    
    private let queue = DispatchQueue(label: "eu.exelban.Stats.FanControl", qos: .utility)
    private var timer: DispatchSourceTimer? = nil
    private var process: Process? = nil
    private var input: FileHandle? = nil
    private var output: Data = Data()
    private var sent: String = ""
    private var starts: [Date] = []
    private var isSleeping: Bool = false
    private var isSpinning: Bool = false // the server still controls the fans
    private var observers: [NSObjectProtocol] = []
    private var profile: PowerMode?? = nil // the one in use
    private var change: (profile: PowerMode?, date: Date)? = nil
    
    // used only on the main queue
    private(set) var status: FanStatus? = nil
    private(set) var hasFailed: Bool = false
    
    static let isAvailable: Bool = (SMC.shared.getValue("FNum") ?? 0) > 0
    
    // MARK: - Profiles
    
    private static let profiles: [PowerMode?] = [nil, .automatic, .low, .high]
    private static func name(_ profile: PowerMode?) -> String { profile.map { "\($0)" } ?? "default" }
    
    // Low and High Power use their curves when the app may control the fans, macOS controls them in the other modes.
    func mode(_ profile: PowerMode?) -> FanMode {
        if let mode = FanMode(rawValue: Store.shared.string(key: "FanControl_\(Self.name(profile))_mode", defaultValue: "")) { return mode }
        return (profile == .low || profile == .high) && FanHelper.isInstalled ? .curve : .automatic
    }
    
    func response(_ profile: PowerMode?) -> FanResponse {
        FanResponse(rawValue: Store.shared.string(key: "FanControl_\(Self.name(profile))_response", defaultValue: "")) ?? .normal
    }
    
    func curve(_ profile: PowerMode?) -> FanCurve {
        FanCurve(Store.shared.string(key: "FanControl_\(Self.name(profile))_curve", defaultValue: "")) ?? Self.preset(profile)
    }
    
    static func preset(_ profile: PowerMode?) -> FanCurve {
        switch profile {
        case .low: return .quiet
        case .high: return .cool
        default: return .balanced
        }
    }
    
    func set(_ curve: FanCurve, profile: PowerMode?) {
        Store.shared.set(key: "FanControl_\(Self.name(profile))_curve", value: curve.stringValue)
        self.queue.async { self.update() }
    }
    
    func set(_ response: FanResponse, profile: PowerMode?) {
        Store.shared.set(key: "FanControl_\(Self.name(profile))_response", value: response.rawValue)
        self.queue.async { self.update() }
    }
    
    // The first change asks for an administrator password. It does nothing when the user cancels it.
    func set(_ mode: FanMode, profile: PowerMode?, completion: @escaping () -> Void) {
        let apply = {
            self.hasFailed = false
            Store.shared.set(key: "FanControl_\(Self.name(profile))_mode", value: mode.rawValue)
            self.queue.async {
                self.starts = []
                self.sent = ""
                self.update()
            }
            completion()
        }
        guard mode != .automatic else { return apply() }
        DispatchQueue.global(qos: .userInitiated).async {
            if !FanHelper.isCurrent {
                SystemControls.runAsAdministrator(
                    FanHelper.install,
                    prompt: localizedString("Stats wants to control the fans. You only have to allow this once.")
                )
            }
            let isInstalled = FanHelper.isCurrent
            DispatchQueue.main.async { isInstalled ? apply() : completion() }
        }
    }
    
    func setHelper(_ state: Bool, completion: @escaping () -> Void) {
        if !state { self.stop() }
        DispatchQueue.global(qos: .userInitiated).async {
            SystemControls.runAsAdministrator(
                state ? FanHelper.install : FanHelper.remove,
                prompt: state ?
                    localizedString("Stats wants to control the fans. You only have to allow this once.") :
                    localizedString("Stats wants to remove its permission to control the fans.")
            )
            DispatchQueue.main.async {
                self.start()
                completion()
            }
        }
    }
    
    // MARK: - Lifecycle
    
    func start() {
        guard Self.isAvailable else { return }
        if self.observers.isEmpty {
            let center = NSWorkspace.shared.notificationCenter
            self.observers = [
                center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [weak self] _ in self?.setSleeping(true) },
                center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in self?.setSleeping(false) }
            ]
        }
        self.queue.async {
            self.starts = []
            self.profile = nil
            self.update()
        }
    }
    
    // The fans are automatic again when this returns, or a moment later: the server resets them when its input is closed.
    func stop() {
        self.observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        self.observers = []
        self.queue.sync {
            self.timer?.cancel()
            self.timer = nil
            self.closeServer()
        }
        self.status = nil
    }
    
    private func setSleeping(_ state: Bool) {
        self.queue.sync {
            self.isSleeping = state
            self.profile = nil
            if state { self.send("release") }
        }
        if !state { self.queue.async { self.update() } }
    }
    
    private func update() {
        let isUsed = Self.profiles.contains { self.mode($0) != .automatic }
        guard isUsed || self.isSlowingDown() else {
            self.timer?.cancel()
            self.timer = nil
            self.closeServer()
            DispatchQueue.main.async { self.status = nil }
            return
        }
        // the power mode can change outside of the app, and the server stops without messages
        if self.timer == nil {
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now() + 3, repeating: 3, leeway: .milliseconds(500))
            timer.setEventHandler { [weak self] in self?.update() }
            timer.resume()
            self.timer = timer
        }
        guard !self.isSleeping else { return }
        
        let profile = self.settledProfile()
        let mode = self.mode(profile)
        if mode == .automatic {
            // no process is needed for the fans that macOS controls
            if !self.isSlowingDown() { self.closeServer() }
            DispatchQueue.main.async { self.status = nil }
            return
        }
        guard self.openServer() else { return }
        self.send(mode == .full ? "full" : "curve \(self.curve(profile).stringValue) \(self.response(profile).rawValue)")
    }
    
    // A loose charger must not switch the fans back and forth, so a new power mode counts after 2 seconds.
    private func settledProfile() -> PowerMode? {
        let current = SystemControls.shared.currentPowerMode
        guard let used = self.profile, used != current else {
            self.profile = .some(current)
            self.change = nil
            return current
        }
        guard let change = self.change, change.profile == current else {
            self.change = (current, Date())
            self.queue.asyncAfter(deadline: .now() + 2.1) { [weak self] in
                guard let self, self.timer != nil else { return }
                self.update()
            }
            return used
        }
        guard change.date.timeIntervalSinceNow <= -2 else { return used }
        self.profile = .some(current)
        self.change = nil
        return current
    }
    
    // MARK: - Server
    
    // The server slows the fans down before it gives them back, closing it stops them at once.
    private func isSlowingDown() -> Bool {
        guard self.isSpinning, let process = self.process, process.isRunning else { return false }
        self.send("auto")
        return self.input != nil
    }
    
    private func openServer() -> Bool {
        if let process = self.process, process.isRunning { return true }
        self.closeServer()
        
        self.starts = self.starts.filter { $0.timeIntervalSinceNow > -60 }
        guard self.starts.count < 3, FanHelper.isCurrent else {
            DispatchQueue.main.async {
                self.status = nil
                self.hasFailed = true
            }
            return false
        }
        self.starts.append(Date())
        
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        process.arguments = ["-n", FanHelper.path, "serve"]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // writing to a server that has stopped must not stop the app
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            self?.queue.async { self?.receive(data) }
        }
        do {
            try process.run()
        } catch let err {
            error("failed to start the fan server: \(err.localizedDescription)")
            return false
        }
        self.process = process
        self.input = input.fileHandleForWriting
        self.output = Data()
        self.sent = ""
        self.send("sensors \(Self.sensors)")
        return true
    }
    
    private func closeServer() {
        try? self.input?.close()
        self.input = nil
        self.process = nil
        self.sent = ""
        self.isSpinning = false
    }
    
    // Every message also shows the server that the app is alive.
    private func send(_ message: String) {
        guard let input = self.input else { return }
        let line = message == self.sent ? "ping" : message
        do {
            try input.write(contentsOf: Data((line + "\n").utf8))
            self.sent = message
        } catch {
            self.closeServer()
        }
    }
    
    private func receive(_ data: Data) {
        self.output.append(data)
        var last: FanStatus? = nil
        while let end = self.output.firstIndex(of: 10) {
            if let status = FanStatus(String(bytes: self.output[self.output.startIndex..<end], encoding: .utf8) ?? "") { last = status }
            self.output.removeSubrange(self.output.startIndex...end)
        }
        guard let last, self.process != nil else { return }
        self.isSpinning = last.level != nil && !last.hasFailed
        DispatchQueue.main.async {
            self.status = last
            self.hasFailed = last.hasFailed
        }
    }
    
    // the curve follows the warmer one of the CPU and the GPU
    private static var sensors: String {
        let reader = TemperatureReader(.combined) { _ in }
        let intel = ["TC0D", "TC0E", "TC0F", "TC0P", "TC0H"].filter { SMC.shared.getValue($0) != nil }.prefix(1)
        let cpu = intel.isEmpty ? reader.list : Array(intel)
        let gpu = SMC.shared.getAllKeys().filter { $0.hasPrefix("Tg") || $0 == "TG0D" || $0 == "TG0P" }
        return [cpu, gpu].filter { !$0.isEmpty }.map { $0.prefix(48).joined(separator: ",") }.joined(separator: ";")
    }
}

// A copy of the smc tool that only root can change, and a sudo rule that allows the current user to start its fan server.
internal enum FanHelper {
    static let path = "/Library/PrivilegedHelperTools/eu.exelban.Stats.Fans"
    
    // sudo skips the files that have a dot in the name
    private static let rule = "/etc/sudoers.d/stats_fans_\(getuid())"
    
    static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: self.path) && FileManager.default.fileExists(atPath: self.rule)
    }
    
    static var isCurrent: Bool {
        guard self.isInstalled, let version = SystemControls.run(self.path, ["version"]) else { return false }
        return version.trimmingCharacters(in: .whitespacesAndNewlines) == "\(FanServer.version)"
    }
    
    static var install: String {
        self.install(source: Bundle.main.path(forResource: "smc", ofType: nil) ?? "", path: self.path, rule: self.rule, owner: "-o root -g wheel")
    }
    
    // Both files get their final names only after they are complete, and the rule only after it is validated.
    static func install(source: String, path: String, rule: String, owner: String) -> String {
        let quote = { (value: String) -> String in "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let tools = (path as NSString).deletingLastPathComponent
        let rules = (rule as NSString).deletingLastPathComponent
        let content = "#\(getuid()) ALL=(root) NOPASSWD: \(path) serve"
        return "/bin/mkdir -p \(quote(tools)) \(quote(rules)) && " +
        "t=$(/usr/bin/mktemp \(quote(tools + "/.stats.XXXXXX"))) && r=$(/usr/bin/mktemp \(quote(rules + "/.stats.XXXXXX"))) && " +
        "/usr/bin/install \(owner) -m 0755 \(quote(source)) \"$t\" && " +
        "/usr/bin/printf '%s\\n' \(quote(content)) > \"$r\" && /bin/chmod 0440 \"$r\" && /usr/sbin/visudo -cqf \"$r\" && " +
        "/bin/mv -f \"$t\" \(quote(path)) && /bin/mv -f \"$r\" \(quote(rule)) || { /bin/rm -f \"$t\" \"$r\"; false; }"
    }
    
    static var remove: String { "/bin/rm -f '\(self.path)' '\(self.rule)'" }
}
