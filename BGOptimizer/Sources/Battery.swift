import Foundation
import IOKit
import IOKit.ps

// The battery right now (for the engine's "stricter on battery" rule and the fast-drain warning), and the watch that notices a
// battery going down fast. READ ONLY: nothing here changes any power setting.

enum BatteryNow {
    /// Percentage and whether on the charger, from the public power API; nil on a Mac without a battery.
    static func read() -> (percent: Int, onAC: Bool)? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let d = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType, let pct = d[kIOPSCurrentCapacityKey] as? Int else { continue }
            return (pct, d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
        }
        return nil
    }

    /// What a full battery holds today, in watt-hours (its present maximum, so it already counts wear); nil if macOS does not say.
    /// Read from the battery's own entry in the I/O Registry, which any user may read.
    static func fullWattHours() -> Double? {
        let entry = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        func property(_ key: String) -> Any? { IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() }
        func number(_ key: String) -> Double? { (property(key) as? NSNumber)?.doubleValue }
        // The capacity in mAh is at the top on older macOS and inside "BatteryData" on newer; "MaxCapacity" is now a percentage, so it is not used.
        let data = property("BatteryData") as? [String: Any]
        let mAh = number("AppleRawMaxCapacity") ?? (data?["AppleRawMaxCapacity"] as? NSNumber)?.doubleValue
            ?? (data?["FullChargeCapacity"] as? NSNumber)?.doubleValue
        guard let capacity = mAh, let mV = number("Voltage") ?? number("AppleRawBatteryVoltage"),
              (500...20_000).contains(capacity), (5_000...30_000).contains(mV) else { return nil }
        return capacity * mV / 1_000_000
    }
}

/// Notices a battery going down fast: at least `minutes` on battery, at least 3 points lost (the battery shows whole percent, so
/// fewer is noise), at a rate of `perHour` or more. Warns at most once every `quietMinutes`. Plugging in starts it over.
struct DrainWatch {
    var perHour = 20.0              // 20 points an hour: a full battery would last 5 hours or less
    var minutes = 10.0
    var quietMinutes = 30.0
    private var samples: [(date: Date, percent: Int)] = []
    private var lastWarning: Date?

    /// Add a reading; returns the rate (points an hour) when it is time to warn.
    mutating func add(_ date: Date, percent: Int, onAC: Bool) -> Double? {
        if onAC { samples.removeAll(); return nil }
        if let last = samples.last, percent > last.percent { samples.removeAll() }       // it charged in between: start over
        samples.append((date, percent))
        samples.removeAll { date.timeIntervalSince($0.date) > (minutes + 5) * 60 }
        guard let first = samples.first, date.timeIntervalSince(first.date) >= minutes * 60 else { return nil }
        let lost = first.percent - percent
        let hours = date.timeIntervalSince(first.date) / 3600
        guard lost >= 3, hours > 0 else { return nil }
        let rate = Double(lost) / hours
        guard rate >= perHour else { return nil }
        if let w = lastWarning, date.timeIntervalSince(w) < quietMinutes * 60 { return nil }
        lastWarning = date
        return rate
    }
}

/// A fast-drain warning, for the panel and the notification.
struct DrainAlert: Equatable {
    var perHour: Double
    var topApps: [String]          // the apps that used the most energy in the last minutes, most first
    var date: Date
}
