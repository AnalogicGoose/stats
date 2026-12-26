//
//  CLPCEnergy.swift
//  Kit
//
//  Live CPU, ANE and DRAM energy counters for macOS 27.
//
//  On macOS 27 the mJ counters of the "Energy Model" IOReport group are only refreshed once in
//  a few minutes for processes other than powermetrics, so a per-second reading is 0 W followed
//  by a spike of hundreds of watts. The CLPC driver publishes the same energy in nJ, updated
//  continuously and readable without root. Its channels are not listed by IOReport, so their
//  descriptors are built from the driver's report IDs.
//
//  Report IDs come from macmon (https://github.com/vladkens/macmon, MIT). The descriptor layout
//  follows the patch by Shirakawa-Kotone and cyhano (https://github.com/exelban/stats/issues/3621).
//

import Foundation
import IOKit

public enum CLPCEnergy {
    public static let group = "CLPC"
    
    public enum Domain: String, CaseIterable {
        case cpu = "CPU Energy"
        case ane = "ANE"
        case ram = "DRAM"
        
        fileprivate var index: UInt64 {
            switch self {
            case .cpu: return 16
            case .ane: return 24
            case .ram: return 26
            }
        }
    }
    
    private struct Keys {
        let cpu: UInt32
        let ane: UInt32
        let ram: UInt32
        
        func key(_ domain: Domain) -> UInt32 {
            switch domain {
            case .cpu: return self.cpu
            case .ane: return self.ane
            case .ram: return self.ram
            }
        }
    }
    
    private static let keys: [String: Keys] = [
        "com.apple.driver.AppleT6000CLPCv3": Keys(cpu: 0x4747_9059, ane: 0x9aaa_17f8, ram: 0xd6ca_0cfb),
        "com.apple.driver.AppleT6002CLPC": Keys(cpu: 0xb501_816b, ane: 0x14d5_a574, ram: 0x7670_4b08),
        "com.apple.driver.AppleT6020CLPC": Keys(cpu: 0xe301_cd75, ane: 0x7415_fb0f, ram: 0x2624_4bb6),
        "com.apple.driver.AppleT6022CLPC": Keys(cpu: 0x76f5_fd21, ane: 0x3c09_7307, ram: 0xe8f2_ddf9),
        "com.apple.driver.AppleT6030CLPC": Keys(cpu: 0xbe03_a01a, ane: 0xb899_0c38, ram: 0x2380_9c0f),
        "com.apple.driver.AppleT6031CLPC": Keys(cpu: 0xd81e_0084, ane: 0x313a_3be1, ram: 0x65ff_699d),
        "com.apple.driver.AppleT6032CLPC": Keys(cpu: 0xf4a2_1308, ane: 0x63dc_8e25, ram: 0x63dc_aae5),
        "com.apple.driver.AppleT6041CLPC": Keys(cpu: 0x263c_f1f0, ane: 0x7849_fb5c, ram: 0xfe93_2624),
        "com.apple.driver.AppleT6050CLPC": Keys(cpu: 0xd3ab_60bb, ane: 0x8c0f_1c59, ram: 0xf3c8_1737),
        "com.apple.driver.AppleT6050dCLPC": Keys(cpu: 0x18b3_010e, ane: 0x188b_d883, ram: 0xa331_96f9),
        "com.apple.driver.AppleT8103CLPCv3": Keys(cpu: 0x2cdd_31f2, ane: 0x0667_fb81, ram: 0xc0c2_0839),
        "com.apple.driver.AppleT8112CLPC": Keys(cpu: 0xb543_5137, ane: 0xea08_9c36, ram: 0x8b6e_0faa),
        "com.apple.driver.AppleT8122CLPC": Keys(cpu: 0x54b5_1c99, ane: 0x960a_fe2f, ram: 0x0b96_41d3),
        "com.apple.driver.AppleT8132CLPC": Keys(cpu: 0x4a85_4d94, ane: 0x1ff4_a9ec, ram: 0x9a44_d225),
        "com.apple.driver.AppleT8140CLPC": Keys(cpu: 0x9bf5_4436, ane: 0x569d_941b, ram: 0x035f_5005),
        "com.apple.driver.AppleT8142CLPC": Keys(cpu: 0x4370_8744, ane: 0xbc5e_fdf0, ram: 0xe136_33aa),
        "com.apple.driver.AppleT8152CLPC": Keys(cpu: 0x485d_4bfc, ane: 0x9380_c6bb, ram: 0xe17c_13bf),
    ]
    
    // The report IDs are specific to macOS 27. Other versions keep using Energy Model.
    public static var isSupportedSystem: Bool {
        #if arch(arm64)
        return ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27
        #else
        return false
        #endif
    }
    
    // Adds the live channels to a dictionary returned by IOReportCopyChannelsInGroup.
    public static func append(_ domains: [Domain], to channels: CFMutableDictionary) {
        guard self.isSupportedSystem else { return }
        let extra = self.channels(domains)
        guard !extra.isEmpty else { return }
        
        let dictionary = channels as NSMutableDictionary
        let list = NSMutableArray(array: dictionary["IOReportChannels"] as? [Any] ?? [])
        extra.forEach { list.add($0) }
        dictionary["IOReportChannels"] = list
    }
    
    private static func channels(_ domains: [Domain]) -> [NSMutableDictionary] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleCLPC"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        
        var list: [NSMutableDictionary] = []
        while case let service = IOIteratorNext(iterator), service != IO_OBJECT_NULL {
            defer { IOObjectRelease(service) }
            
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS,
                  let property = IORegistryEntryCreateCFProperty(service, "CFBundleIdentifier" as CFString, kCFAllocatorDefault, 0),
                  let bundle = property.takeRetainedValue() as? String,
                  let keys = self.keys[bundle] else { continue }
            
            for domain in domains {
                list.append(self.channel(driver: id, report: domain.index << 32 | UInt64(keys.key(domain)), name: domain.rawValue))
            }
        }
        return list
    }
    
    private static func channel(driver: UInt64, report: UInt64, name: String) -> NSMutableDictionary {
        let type: Int64 = 1 | (2 << 16) | (1 << 32) // simple format, power category, one element
        let unit: Int64 = (3 << 56) | (118 << 32) // nJ
        // IOReport caches derived fields in the descriptor, so it has to stay mutable.
        return [
            "DriverID": NSNumber(value: driver),
            "DriverName": "AppleCLPC",
            "IOReportGroupName": self.group,
            "IOReportSubGroupName": "Energy Counters",
            "IOReportChannelInfo": ["IOReportChannelUnit": NSNumber(value: unit)],
            "LegendChannel": [NSNumber(value: report), NSNumber(value: type), name] as [Any]
        ]
    }
}

// Turns a growing energy counter into watts.
public struct EnergyMeter {
    private var energy: Double? = nil
    private var time: TimeInterval = 0
    private var isBatched: Bool = false
    
    public init() {}
    
    // A batched counter stands still and then jumps. Its energy is averaged over the whole time since
    // the previous jump, because dividing it by one reading interval reports power that was never drawn.
    public mutating func power(_ energy: Double, at time: TimeInterval, batched: Bool) -> Double {
        guard let previous = self.energy, self.isBatched == batched, energy >= previous else {
            self.energy = energy
            self.time = time
            self.isBatched = batched
            return 0
        }
        if batched && energy == previous { return 0 }
        
        let elapsed = time - self.time
        guard elapsed > 0 else { return 0 }
        self.energy = energy
        self.time = time
        return (energy - previous) / elapsed
    }
}
