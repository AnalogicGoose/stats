//
//  hardware.swift
//  SMC
//
//  The fans and the temperatures of this Mac.
//

import Foundation

final class SMCFans: FanHardware {
    private let fans: [(min: Double, max: Double)]
    private var targets: [Int: Int] = [:]
    private var checks: Int = 0
    
    // every CPU and GPU sensor of an Apple silicon chip
    private lazy var chipSensors: [String] = SMC.shared.getAllKeys().filter { key in ["Tp", "Te", "Tg"].contains { key.hasPrefix($0) } }
    
    init() {
        let count = min(max(Int(SMC.shared.getValue("FNum") ?? 0), 0), 10)
        self.fans = (0..<count).map { id in
            (SMC.shared.getValue("F\(id)Mn") ?? 0, SMC.shared.getValue("F\(id)Mx") ?? 0)
        }
    }
    
    // a fan that does not spin has no value
    var speeds: [Int] {
        self.fans.indices.map { Int((SMC.shared.getValue("F\($0)Ac") ?? 0).rounded()) }
    }
    
    func temperature(_ keys: [String]) -> Double? {
        let values = self.values(keys)
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }
    
    func hottest() -> Double? {
        self.values(self.chipSensors).max()
    }
    
    private func values(_ keys: [String]) -> [Double] {
        keys.compactMap { SMC.shared.getValue($0) }.filter { $0 >= 10 && $0 <= 130 }
    }
    
    func set(level: Double) -> Bool {
        guard !self.fans.isEmpty, self.fans.allSatisfy({ $0.min > 0 && $0.max > $0.min }) else { return false }
        // macOS can take the fans back, for example after sleep
        self.checks += 1
        let verify = self.checks % 5 == 0
        
        var pending: [Int: Int] = [:]
        for (id, limits) in self.fans.enumerated() {
            let speed = Int((limits.min + (limits.max - limits.min) * min(max(level, 0), 100) / 100).rounded())
            let target = self.targets[id]
            let isApplied = target.map { abs($0 - speed) < 50 && !(verify && !self.isForced(id, $0)) } ?? false
            if !isApplied { pending[id] = speed }
        }
        pending.forEach { SMC.shared.setFanSpeed($0.key, speed: $0.value) }
        
        // a new target can be read only some milliseconds after it is written
        for _ in 0..<50 {
            for (id, speed) in pending where self.isForced(id, speed) {
                self.targets[id] = speed
                pending[id] = nil
            }
            if pending.isEmpty { return true }
            usleep(10_000)
        }
        for (id, speed) in pending {
            let mode = SMC.shared.getValue(SMC.shared.fanModeKey(id)) ?? -1
            print("fan \(id): set \(speed), read \(SMC.shared.getValue("F\(id)Tg") ?? -1), mode \(mode)")
        }
        return false
    }
    
    private func isForced(_ id: Int, _ speed: Int) -> Bool {
        guard SMC.shared.getValue(SMC.shared.fanModeKey(id)) == 1, let target = SMC.shared.getValue("F\(id)Tg") else { return false }
        return abs(target - Double(speed)) < 50
    }
    
    func release() -> Bool {
        self.targets = [:]
        self.fans.indices.forEach { SMC.shared.setFanMode($0, mode: .automatic) }
        #if arch(arm64)
        guard SMC.shared.resetFanControl() else { return false }
        #endif
        return self.fans.indices.allSatisfy { SMC.shared.getValue(SMC.shared.fanModeKey($0)) != 1 }
    }
}

private var isInterrupted: sig_atomic_t = 0

func serveFans() {
    [SIGTERM, SIGINT, SIGHUP].forEach { signal($0) { _ in isInterrupted = 1 } }
    signal(SIGPIPE, SIG_IGN)
    FanServer(SMCFans(), isStopped: { isInterrupted != 0 }, output: { line in
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }).run()
}
