import Foundation
import IOKit.ps
import Combine

/// Watches for Low Power Mode and a low battery, so Snowfall can slow down by itself.
final class PowerMonitor: NSObject, ObservableObject {
    static let shared = PowerMonitor()

    @Published private(set) var lowPower = false
    @Published private(set) var reason = ""
    private var source: CFRunLoopSource?

    /// On battery at or below this percentage counts as "low battery".
    static let lowBatteryPercent = 20

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(powerStateChanged),
                                               name: .NSProcessInfoPowerStateDidChange, object: nil)
        // Called by the system whenever the battery level or power source changes.
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            Unmanaged<PowerMonitor>.fromOpaque(ctx).takeUnretainedValue().refresh()
        }, ctx)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
            source = src
        }
        refresh()
    }

    @objc private func powerStateChanged() {
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }

    func refresh() {
        let lpm = ProcessInfo.processInfo.isLowPowerModeEnabled
        let battery = Self.batteryLow()
        var low = lpm || battery
        #if SNOWFALL_DEV
        if ProcessInfo.processInfo.environment["SNOWFALL_FORCE_LOWPOWER"] != nil { low = true }
        #endif
        let why = lpm ? "Low Power Mode is on" : (battery ? "the battery is at \(Self.lowBatteryPercent)% or less" : "")
        if low != lowPower { lowPower = low }
        if why != reason { reason = why }
    }

    private static func batteryLow() -> Bool {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return false }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            guard (d[kIOPSPowerSourceStateKey] as? String) == kIOPSBatteryPowerValue else { return false }
            let cur = d[kIOPSCurrentCapacityKey] as? Int ?? 100
            let mx = d[kIOPSMaxCapacityKey] as? Int ?? 100
            return mx > 0 && cur * 100 <= lowBatteryPercent * mx
        }
        return false
    }
}
