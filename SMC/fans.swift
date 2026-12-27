//
//  fans.swift
//  SMC
//
//  Fan curves and the server that applies them.
//
//  The fans can be changed only by root, so the curve runs in a separate process. It is controlled over the standard
//  input and gives the fans back to macOS when the input is closed or when the app stops responding.
//

import Foundation

public struct FanCurve: Equatable {
    public struct Point: Equatable {
        public var temperature: Int
        public var level: Int
        
        public init(_ temperature: Int, _ level: Int) {
            self.temperature = temperature
            self.level = level
        }
    }
    
    public static let temperatures = 30...100
    public static let quiet = FanCurve([Point(50, 0), Point(60, 4), Point(70, 18), Point(80, 30), Point(90, 65), Point(100, 100)])
    public static let balanced = FanCurve([Point(50, 0), Point(60, 14), Point(70, 30), Point(80, 46), Point(90, 70), Point(100, 100)])
    // never stops the fans
    public static let cool = FanCurve([Point(40, 5), Point(60, 25), Point(70, 38), Point(80, 67), Point(90, 85), Point(100, 100)])
    
    public private(set) var points: [Point]
    
    private init(_ points: [Point]) {
        self.points = points
    }
    
    // "50:0,60:10,...", both numbers have to grow
    public init?(_ value: String) {
        let points = value.split(separator: ",", omittingEmptySubsequences: false).map { part -> Point? in
            let numbers = part.split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
            guard numbers.count == 2, let temperature = numbers[0], let level = numbers[1],
                  Self.temperatures.contains(temperature), (0...100).contains(level) else { return nil }
            return Point(temperature, level)
        }
        guard (2...12).contains(points.count), !points.contains(where: { $0 == nil }) else { return nil }
        let list = points.compactMap { $0 }
        guard zip(list, list.dropFirst()).allSatisfy({ $0.temperature < $1.temperature && $0.level <= $1.level }) else { return nil }
        self.points = list
    }
    
    public var stringValue: String {
        self.points.map { "\($0.temperature):\($0.level)" }.joined(separator: ",")
    }
    
    public func level(at temperature: Double) -> Double {
        guard let first = self.points.first, let last = self.points.last else { return 100 }
        if temperature <= Double(first.temperature) { return Double(first.level) }
        for (a, b) in zip(self.points, self.points.dropFirst()) where temperature <= Double(b.temperature) {
            let part = (temperature - Double(a.temperature)) / Double(b.temperature - a.temperature)
            return Double(a.level) + part * Double(b.level - a.level)
        }
        return Double(last.level)
    }
    
    // The fans never run slower than this, whatever the curve says.
    public static func minimum(at temperature: Double) -> Double {
        temperature < 80 ? 0 : min(30 + (temperature - 80) * 3.5, 100)
    }
    
    // Moves one point, as far as its neighbors and the minimum allow.
    public mutating func move(_ index: Int, to point: Point) {
        guard self.points.indices.contains(index) else { return }
        let gap = 3
        let lowest = index > 0 ? self.points[index - 1].temperature + gap : Self.temperatures.lowerBound
        let highest = index < self.points.count - 1 ? self.points[index + 1].temperature - gap : Self.temperatures.upperBound
        guard lowest <= highest else { return }
        let temperature = min(max(point.temperature, lowest), highest)
        
        let slowest = max(index > 0 ? self.points[index - 1].level : 0, Int(Self.minimum(at: Double(temperature)).rounded(.up)))
        let fastest = index < self.points.count - 1 ? self.points[index + 1].level : 100
        guard slowest <= fastest else { return }
        self.points[index] = Point(temperature, min(max(point.level, slowest), fastest))
    }
}

// How readily the fans follow the temperature.
public enum FanResponse: String, CaseIterable {
    case relaxed
    case normal
    case quick
    
    // seconds, a shorter change of the temperature is mostly ignored
    var smoothing: Double {
        switch self {
        case .relaxed: return 6
        case .normal: return 3
        case .quick: return 1.5
        }
    }
    // the fans slow down only after the temperature drops by this many degrees
    var hysteresis: Double {
        switch self {
        case .relaxed: return 5
        case .normal: return 3
        case .quick: return 1
        }
    }
    // percent per second
    var rise: Double {
        switch self {
        case .relaxed: return 5
        case .normal: return 10
        case .quick: return 15
        }
    }
    var fall: Double {
        switch self {
        case .relaxed: return 2
        case .normal: return 3
        case .quick: return 6
        }
    }
}

public enum FanCommand: Equatable {
    case automatic
    case curve(FanCurve, FanResponse = .normal)
    case full
}

// Decides how fast the fans have to run, nil leaves them to macOS.
public struct FanRegulator {
    public private(set) var level: Double? = nil
    public private(set) var temperature: Double? = nil
    private var hottest: Double? = nil
    private var waiting: Double = 0
    private var held: Double? = nil // the temperature that the curve uses, it drops later than the real one
    
    private static let hot: Double = 90 // the fans speed up at the full rate from here, whatever the response is
    private static let critical: Double = 105
    private static let rise: Double = 10 // percent per second
    private static let startTime: Double = 10 // a fan that does not start must not stop the other ones
    
    public init() {}
    
    public mutating func update(_ command: FanCommand, temperature: Double?, hottest: Double?, isSpinning: Bool = true, elapsed: Double) -> Double? {
        // one core gets hot within milliseconds, the fans must not follow it
        let smooth = { (old: Double?, new: Double?, time: Double) -> Double? in
            guard let new else { return nil }
            return old.map { $0 + (new - $0) * min(max(elapsed / time, 0), 1) } ?? new
        }
        var response = FanResponse.normal
        if case .curve(_, let value) = command { response = value }
        let isHot = (temperature ?? 0) >= Self.hot
        self.temperature = smooth(self.temperature, temperature, isHot ? min(response.smoothing, 3) : response.smoothing)
        self.hottest = smooth(self.hottest, hottest, 3)
        if case .curve = command {} else { self.held = nil }
        
        switch command {
        case .automatic:
            // slows down before macOS takes over, unless it is too warm for that
            guard let level = self.level else { break }
            let next = level - Self.rise * elapsed
            self.level = next > self.temperature.map(FanCurve.minimum) ?? 100 ? next : nil
        case .full:
            self.level = min((self.level ?? 0) + Self.rise * elapsed, 100)
        case .curve(let curve, _):
            guard let temperature = self.temperature else {
                self.held = nil
                self.level = nil
                break
            }
            let held = min(max(self.held ?? temperature, temperature), temperature + response.hysteresis)
            self.held = held
            var target = max(curve.level(at: held), FanCurve.minimum(at: temperature))
            if let hottest = self.hottest, hottest >= Self.critical { target = 100 }
            
            // below the curve the fans slow down first, then macOS takes over
            guard target > 0 || self.level != nil else { break }
            let level = self.level ?? 0
            if target > level {
                let rise = isHot || target == 100 ? max(response.rise, Self.rise) : response.rise
                self.level = min(level + rise * elapsed, target)
            } else {
                let next = max(level - response.fall * elapsed, target)
                self.level = next > 0 ? next : nil
            }
        }
        
        // A stopped fan needs a few seconds to start and then jumps to its target, so the target stays low until it spins.
        if let level = self.level, !isSpinning, self.waiting < Self.startTime {
            self.waiting += elapsed
            self.level = min(level, 1)
        } else if self.level == nil || isSpinning {
            self.waiting = 0
        }
        return self.level
    }
}

public protocol FanHardware: AnyObject {
    var speeds: [Int] { get }
    func temperature(_ keys: [String]) -> Double?
    func hottest() -> Double?
    func set(level: Double) -> Bool
    func release() -> Bool
}

public final class FanServer {
    // the installed copy is replaced when this changes
    public static let version = 4
    
    private let hardware: FanHardware
    private let input: Int32
    private let output: (String) -> Void
    private let interval: Double
    private let timeout: Double
    private let isStopped: () -> Bool
    
    private var command: FanCommand = .automatic
    private var regulator = FanRegulator()
    private var sensors: [[String]] = []
    private var isForced: Bool = false
    private var failures: Int = 0
    
    public init(
        _ hardware: FanHardware, input: Int32 = STDIN_FILENO, interval: Double = 1, timeout: Double = 10,
        isStopped: @escaping () -> Bool = { false }, output: @escaping (String) -> Void
    ) {
        self.hardware = hardware
        self.input = input
        self.interval = interval
        self.timeout = timeout
        self.isStopped = isStopped
        self.output = output
    }
    
    // does not count the time when the Mac sleeps
    private static var now: Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000 }
    
    // Returns when the app is gone. The fans are automatic at that moment.
    public func run() {
        defer { self.release() }
        var buffer = Data()
        var lastMessage = Self.now
        var lastTick = lastMessage
        
        while !self.isStopped() {
            var descriptor = pollfd(fd: self.input, events: Int16(POLLIN), revents: 0)
            let wait = max(lastTick + self.interval - Self.now, 0)
            let result = poll(&descriptor, 1, Int32((wait * 1000).rounded(.up)))
            if result < 0 && errno != EINTR { return }
            
            if result > 0 {
                var bytes = [UInt8](repeating: 0, count: 1024)
                let count = read(self.input, &bytes, bytes.count)
                if count == 0 || (count < 0 && errno != EINTR && errno != EAGAIN) { return }
                if count > 0 {
                    buffer.append(contentsOf: bytes.prefix(count))
                    lastMessage = Self.now
                }
                while let end = buffer.firstIndex(of: 10) {
                    self.handle(String(bytes: buffer[buffer.startIndex..<end], encoding: .utf8) ?? "")
                    buffer.removeSubrange(buffer.startIndex...end)
                }
                if buffer.count > 4096 { return }
            }
            
            let now = Self.now
            if now - lastMessage > self.timeout { return }
            if now - lastTick >= self.interval {
                self.tick(now - lastTick)
                lastTick = now
            }
        }
    }
    
    private func handle(_ line: String) {
        let parts = line.split(separator: " ").map(String.init)
        switch (parts.first, parts.count) {
        case ("auto", 1): self.set(.automatic)
        case ("full", 1): self.set(.full)
        case ("curve", 3):
            // a broken curve must not keep the previous one
            if let curve = FanCurve(parts[1]), let response = FanResponse(rawValue: parts[2]) {
                self.set(.curve(curve, response))
            } else {
                self.reset()
            }
        case ("release", 1): self.reset()
        case ("sensors", 2):
            self.sensors = parts[1].split(separator: ";").map { group in
                group.split(separator: ",").map(String.init).filter { $0.utf8.count == 4 && $0.hasPrefix("T") }
            }.filter { !$0.isEmpty }
        default: break // "ping" only shows that the app is alive
        }
    }
    
    private func set(_ command: FanCommand) {
        // the same command again is a new attempt after a failure
        guard command != self.command || self.failures > 0 else { return }
        self.command = command
        self.failures = 0
    }
    
    // without slowing down first
    private func reset() {
        self.command = .automatic
        self.failures = 0
        self.regulator = FanRegulator()
        self.release()
    }
    
    private func tick(_ elapsed: Double) {
        let temperature = self.sensors.compactMap { self.hardware.temperature($0) }.max()
        let hottest = self.command == .automatic ? nil : self.hardware.hottest()
        let isSpinning = self.hardware.speeds.allSatisfy { $0 > 0 }
        let level = self.regulator.update(self.command, temperature: temperature, hottest: hottest, isSpinning: isSpinning, elapsed: elapsed)
        
        if self.failures < 3 {
            if let level {
                self.isForced = true
                self.failures = self.hardware.set(level: level) ? 0 : self.failures + 1
                if self.failures == 3 { self.release() }
            } else {
                self.release()
            }
        }
        
        let number = { (value: Double?) -> String in value.map { String(Int($0.rounded())) } ?? "-" }
        let state = self.failures == 3 ? "error" : "ok"
        let speeds = self.hardware.speeds.map(String.init).joined(separator: ",")
        self.output("status \(state) \(number(self.regulator.temperature)) \(number(level)) \(speeds)")
    }
    
    private func release() {
        guard self.isForced else { return }
        for _ in 0..<5 {
            if self.hardware.release() {
                self.isForced = false
                return
            }
            usleep(200_000)
        }
    }
}
