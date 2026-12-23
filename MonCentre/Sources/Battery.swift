import Foundation
import IOKit.ps

final class Battery: ObservableObject {
    @Published private(set) var level = 100
    @Published private(set) var plugged = false
    @Published private(set) var charging = false
    @Published private(set) var minutes: Int?
    var onPlug: (() -> Void)?
    var onLow: (() -> Void)?
    private var ready = false

    func start() {
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource({ ctx in
            Unmanaged<Battery>.fromOpaque(ctx!).takeUnretainedValue().update()
        }, ctx)?.takeRetainedValue() { CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes) }
        update()
        ready = true
    }

    private func update() {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef], let first = list.first,
              let d = IOPSGetPowerSourceDescription(blob, first)?.takeUnretainedValue() as? [String: Any] else { return }
        let oldLevel = level, wasPlugged = plugged
        level = d[kIOPSCurrentCapacityKey] as? Int ?? level
        plugged = d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
        charging = d[kIOPSIsChargingKey] as? Bool ?? false
        let m = d[charging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? Int ?? -1
        minutes = m > 0 ? m : nil
        guard ready else { return }
        if plugged && !wasPlugged { onPlug?() }
        if !plugged, [20, 10].contains(where: { oldLevel > $0 && level <= $0 }) { onLow?() }
    }
}
