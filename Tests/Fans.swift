//
//  Fans.swift
//  Tests
//
//  The curve, its safety limits and the server that applies it. No test reaches the real fans.
//

import XCTest
import Kit

private final class FakeFans: FanHardware {
    private let lock = NSLock()
    private var _levels: [Double] = []
    private var _isForced = false
    private var _value: Double? = 60
    var works = true
    
    var speeds: [Int] { [2000] }
    var levels: [Double] { self.lock.withLock { self._levels } }
    var isForced: Bool { self.lock.withLock { self._isForced } }
    var value: Double? {
        get { self.lock.withLock { self._value } }
        set { self.lock.withLock { self._value = newValue } }
    }
    
    func temperature(_ keys: [String]) -> Double? { self.value }
    func hottest() -> Double? { self.value }
    func set(level: Double) -> Bool {
        self.lock.withLock {
            self._isForced = true
            self._levels.append(level)
        }
        return self.works
    }
    func release() -> Bool {
        self.lock.withLock { self._isForced = false }
        return true
    }
}

class FansTests: XCTestCase {
    private func run(_ fans: FakeFans, timeout: Double = 10, _ body: (FileHandle, () -> Bool) -> Void) -> [String] {
        let pipe = Pipe()
        let lock = NSLock()
        var lines: [String] = []
        let isFinished = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            FanServer(fans, input: pipe.fileHandleForReading.fileDescriptor, interval: 0.02, timeout: timeout) { line in
                lock.withLock { lines.append(line) }
            }.run()
            isFinished.signal()
        }
        body(pipe.fileHandleForWriting) { isFinished.wait(timeout: .now() + 2) == .success }
        return lock.withLock { lines }
    }
    
    func testCurveFormat() {
        [FanCurve.quiet, .balanced, .cool].forEach { XCTAssertEqual(FanCurve($0.stringValue), $0) }
        ["", "50", "50:0", "50:0,40:10", "50:20,60:10", "50:0,60:101", "10:0,60:50", "50:0,,60:10", "50:0,60:10;rm"].forEach {
            XCTAssertNil(FanCurve($0), $0)
        }
    }
    
    func testCurveLevel() {
        let curve = FanCurve("50:0,60:20,100:100")!
        XCTAssertEqual(curve.level(at: 20), 0)
        XCTAssertEqual(curve.level(at: 55), 10, accuracy: 0.001)
        XCTAssertEqual(curve.level(at: 80), 60, accuracy: 0.001)
        XCTAssertEqual(curve.level(at: 120), 100)
    }
    
    func testPresetsAreAboveTheMinimum() {
        for curve in [FanCurve.quiet, .balanced, .cool] {
            for value in 30...110 {
                XCTAssertGreaterThanOrEqual(curve.level(at: Double(value)), FanCurve.minimum(at: Double(value)) - 0.001, "\(value)")
            }
        }
    }
    
    func testMoveKeepsTheOrderAndTheMinimum() {
        var curve = FanCurve.quiet
        curve.move(4, to: FanCurve.Point(90, 0))
        XCTAssertEqual(curve.points[4], FanCurve.Point(90, 65))
        curve.move(1, to: FanCurve.Point(200, 100))
        XCTAssertEqual(curve.points[1], FanCurve.Point(67, 18))
        curve.move(0, to: FanCurve.Point(0, -5))
        XCTAssertEqual(curve.points[0], FanCurve.Point(30, 0))
        curve.move(42, to: FanCurve.Point(50, 50))
        XCTAssertEqual(FanCurve(curve.stringValue), curve)
    }
    
    func testRegulator() {
        var regulator = FanRegulator()
        let quiet = FanCommand.curve(FanCurve("50:0,60:10,100:10")!)
        XCTAssertNil(regulator.update(.automatic, temperature: 90, hottest: 90, elapsed: 1))
        
        regulator = FanRegulator()
        XCTAssertNil(regulator.update(quiet, temperature: 45, hottest: 50, elapsed: 1), "macOS controls the fans below the curve")
        for _ in 0..<60 { _ = regulator.update(quiet, temperature: 90, hottest: 95, elapsed: 1) }
        XCTAssertEqual(regulator.level ?? 0, 65, accuracy: 0.5, "the minimum is stronger than the curve")
        for _ in 0..<60 { _ = regulator.update(quiet, temperature: 90, hottest: 110, elapsed: 1) }
        XCTAssertEqual(regulator.level, 100, "a single hot core is enough")
        XCTAssertEqual(regulator.update(quiet, temperature: 90, hottest: 90, elapsed: 1) ?? 0, 100, accuracy: 3.1, "slows down gradually")
        for _ in 0..<120 { _ = regulator.update(quiet, temperature: 48, hottest: 48, elapsed: 1) }
        XCTAssertEqual(regulator.level ?? 0, 1, accuracy: 0.1, "keeps a slow speed until it is clearly cooler")
        for _ in 0..<30 { _ = regulator.update(quiet, temperature: 44, hottest: 44, elapsed: 1) }
        XCTAssertNil(regulator.level)
        
        var levels = (0..<12).map { _ in regulator.update(.full, temperature: 50, hottest: 50, elapsed: 1) ?? 0 }
        XCTAssertEqual(levels, [10, 20, 30, 40, 50, 60, 70, 80, 90, 100, 100, 100], "speeds up gradually")
        levels = (0..<9).map { _ in regulator.update(.automatic, temperature: 50, hottest: nil, elapsed: 1) ?? 0 }
        XCTAssertEqual(levels, [90, 80, 70, 60, 50, 40, 30, 20, 10], "slows down gradually")
        XCTAssertNil(regulator.update(.automatic, temperature: 50, hottest: nil, elapsed: 1))
        
        for _ in 0..<20 { _ = regulator.update(.full, temperature: 95, hottest: 95, elapsed: 1) }
        for _ in 0..<2 { _ = regulator.update(.automatic, temperature: 95, hottest: nil, elapsed: 1) }
        XCTAssertNil(regulator.level, "macOS takes over early when it is warm")
        XCTAssertNil(regulator.update(quiet, temperature: nil, hottest: 90, elapsed: 1), "macOS controls the fans without a temperature")
    }
    
    func testResponse() {
        let curve = FanCurve("50:0,60:50,100:100")!
        var rises: [Double] = [], falls: [Double] = []
        for response in FanResponse.allCases {
            var regulator = FanRegulator()
            for _ in 0..<60 { _ = regulator.update(.curve(curve, response), temperature: 55, hottest: 55, elapsed: 1) }
            XCTAssertEqual(regulator.level ?? 0, 25, accuracy: 0.1)
            _ = regulator.update(.curve(curve, response), temperature: 85, hottest: 85, elapsed: 1)
            rises.append((regulator.level ?? 0) - 25)
            for _ in 0..<60 { _ = regulator.update(.curve(curve, response), temperature: 85, hottest: 85, elapsed: 1) }
            for _ in 0..<5 { _ = regulator.update(.curve(curve, response), temperature: 60, hottest: 60, elapsed: 1) }
            falls.append(81.25 - (regulator.level ?? 0))
        }
        XCTAssertEqual(rises, [5, 10, 15])
        XCTAssertEqual(falls, falls.sorted())
        XCTAssertGreaterThan(falls[0], 0)
        
        var regulator = FanRegulator()
        for _ in 0..<60 { _ = regulator.update(.curve(curve, .relaxed), temperature: 55, hottest: 55, elapsed: 1) }
        for _ in 0..<60 { _ = regulator.update(.curve(curve, .relaxed), temperature: 51, hottest: 51, elapsed: 1) }
        XCTAssertEqual(regulator.level ?? 0, 25, accuracy: 0.5, "a small drop does not change the speed")
        _ = regulator.update(.curve(curve, .relaxed), temperature: 95, hottest: 95, elapsed: 1)
        XCTAssertEqual(regulator.level ?? 0, 35, accuracy: 0.5, "a hot chip does not wait for a relaxed response")
    }
    
    func testStartsSlowlyFromAStandstill() {
        var regulator = FanRegulator()
        for _ in 0..<5 {
            XCTAssertEqual(regulator.update(.full, temperature: 50, hottest: 50, isSpinning: false, elapsed: 1), 1)
        }
        XCTAssertEqual(regulator.update(.full, temperature: 50, hottest: 50, isSpinning: true, elapsed: 1), 11)
        XCTAssertEqual(regulator.update(.full, temperature: 50, hottest: 50, isSpinning: true, elapsed: 1), 21)
        
        regulator = FanRegulator()
        for _ in 0..<30 { _ = regulator.update(.full, temperature: 50, hottest: 50, isSpinning: false, elapsed: 1) }
        XCTAssertEqual(regulator.level, 100, "a broken fan does not stop the other ones")
    }
    
    func testServerReleasesTheFansWhenTheAppIsGone() {
        let fans = FakeFans()
        let lines = self.run(fans) { input, isFinished in
            input.write(Data("sensors Tp00;Tg00\nfull\n".utf8))
            Thread.sleep(forTimeInterval: 0.3)
            XCTAssertTrue(fans.isForced)
            XCTAssertLessThan(fans.levels.first ?? 100, 5)
            XCTAssertEqual(fans.levels, fans.levels.sorted())
            input.closeFile()
            XCTAssertTrue(isFinished())
        }
        XCTAssertFalse(fans.isForced)
        XCTAssertTrue(lines.contains { $0.hasPrefix("status ok 60 ") && $0.hasSuffix(" 2000") }, "\(lines.last ?? "")")
    }
    
    func testServerReleasesTheFansWhenTheAppHangs() {
        let fans = FakeFans()
        _ = self.run(fans, timeout: 0.2) { input, isFinished in
            input.write(Data("full\n".utf8))
            XCTAssertTrue(isFinished())
            XCTAssertFalse(fans.isForced)
            input.closeFile()
        }
        XCTAssertFalse(fans.levels.isEmpty)
    }
    
    func testServerRejectsWrongMessages() {
        let fans = FakeFans()
        _ = self.run(fans) { input, isFinished in
            input.write(Data("sensors Tp00\nfull\n".utf8))
            Thread.sleep(forTimeInterval: 0.2)
            XCTAssertTrue(fans.isForced)
            input.write(Data("curve 50:0,40:100 normal\n".utf8))
            Thread.sleep(forTimeInterval: 0.2)
            XCTAssertFalse(fans.isForced, "a broken curve gives the fans back")
            input.write(Data("curve 50:20,60:100 normal\n".utf8))
            Thread.sleep(forTimeInterval: 0.2)
            XCTAssertTrue(fans.isForced)
            input.write(Data("curve 50:20,60:100 fast\n".utf8))
            Thread.sleep(forTimeInterval: 0.2)
            XCTAssertFalse(fans.isForced, "so does a wrong response")
            input.write(Data("set F0Tg 0\nfull now\n\n".utf8))
            Thread.sleep(forTimeInterval: 0.2)
            XCTAssertFalse(fans.isForced)
            input.write(Data("full\n".utf8))
            Thread.sleep(forTimeInterval: 0.2)
            XCTAssertTrue(fans.isForced)
            input.write(Data("release\n".utf8))
            Thread.sleep(forTimeInterval: 0.1)
            XCTAssertFalse(fans.isForced, "without slowing down, for sleep")
            input.closeFile()
            XCTAssertTrue(isFinished())
        }
    }
    
    func testServerGivesUpWhenTheFansDoNotFollow() {
        let fans = FakeFans()
        fans.works = false
        let lines = self.run(fans) { input, isFinished in
            input.write(Data("full\n".utf8))
            Thread.sleep(forTimeInterval: 0.4)
            XCTAssertFalse(fans.isForced)
            XCTAssertEqual(fans.levels.count, 3)
            fans.works = true
            input.write(Data("full\n".utf8))
            Thread.sleep(forTimeInterval: 0.2)
            XCTAssertTrue(fans.isForced, "the same command is a new attempt")
            fans.works = false
            Thread.sleep(forTimeInterval: 0.3)
            input.closeFile()
            XCTAssertTrue(isFinished())
        }
        XCTAssertTrue(lines.last?.hasPrefix("status error") == true, "\(lines.last ?? "")")
    }
}
