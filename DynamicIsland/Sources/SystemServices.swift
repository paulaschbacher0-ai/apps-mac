import AppKit
import CoreMediaIO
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

/// Minuteur unique, comme celui de l'iPhone.
final class Countdown: ObservableObject {
    @Published private(set) var total = 0.0
    @Published private(set) var end: Date?
    @Published private(set) var pausedLeft: Double?
    var onDone: (() -> Void)?
    private var timer: Timer?

    var isActive: Bool { end != nil || pausedLeft != nil }
    var isPaused: Bool { pausedLeft != nil }
    func left(at date: Date = Date()) -> Double { pausedLeft ?? max(0, end?.timeIntervalSince(date) ?? 0) }

    func start(_ seconds: Double) { total = seconds; run(seconds) }
    func toggle() {
        if let left = pausedLeft { run(left) } else if end != nil {
            pausedLeft = left(); end = nil; timer?.invalidate()
        }
    }
    func add(_ s: Double) {
        let l = left() + s
        total = max(total, l)
        if isPaused { pausedLeft = l } else { run(l) }
    }
    func cancel() { timer?.invalidate(); end = nil; pausedLeft = nil }

    private func run(_ seconds: Double) {
        timer?.invalidate()
        pausedLeft = nil
        end = Date().addingTimeInterval(seconds)
        let t = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in self?.cancel(); self?.onDone?() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
}

/// Indique si une caméra est utilisée, sans jamais y accéder.
enum CameraWatch {
    static func inUse() -> Bool {
        var addr = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
                                             mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                             mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        let sys = CMIOObjectID(kCMIOObjectSystemObject)
        var size: UInt32 = 0, used: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(sys, &addr, 0, nil, &size) == noErr, size > 0 else { return false }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / 4)
        guard CMIOObjectGetPropertyData(sys, &addr, 0, nil, size, &used, &ids) == noErr else { return false }
        addr.mSelector = CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere)
        return ids.contains { id in
            var on: UInt32 = 0
            return CMIOObjectGetPropertyData(id, &addr, 0, nil, 4, &used, &on) == noErr && on != 0
        }
    }
}
