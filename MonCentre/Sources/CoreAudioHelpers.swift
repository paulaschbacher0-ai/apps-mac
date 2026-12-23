import CoreAudio
import Foundation

/// Lecture et écriture des propriétés Core Audio.
extension AudioObjectID {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope,
                                _ element: AudioObjectPropertyElement) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    func read<T>(_ selector: AudioObjectPropertySelector, default value: T,
                 scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                 element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> T? {
        var addr = Self.address(selector, scope, element)
        var size = UInt32(MemoryLayout<T>.size)
        var out = value
        let status = withUnsafeMutablePointer(to: &out) {
            AudioObjectGetPropertyData(self, &addr, 0, nil, &size, $0)
        }
        return status == noErr ? out : nil
    }

    func readString(_ selector: AudioObjectPropertySelector) -> String? {
        var addr = Self.address(selector, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var out: Unmanaged<CFString>?
        let status = withUnsafeMutablePointer(to: &out) {
            AudioObjectGetPropertyData(self, &addr, 0, nil, &size, $0)
        }
        guard status == noErr, let out else { return nil }
        return out.takeRetainedValue() as String
    }

    func readIDs(_ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var addr = Self.address(selector, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(self, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(self, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    @discardableResult
    func write<T: BitwiseCopyable>(_ selector: AudioObjectPropertySelector, _ value: T,
                  scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                  element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> Bool {
        var addr = Self.address(selector, scope, element)
        var v = value
        return AudioObjectSetPropertyData(self, &addr, 0, nil, UInt32(MemoryLayout<T>.size), &v) == noErr
    }

    func listen(_ selector: AudioObjectPropertySelector, queue: DispatchQueue, _ handler: @escaping () -> Void) {
        var addr = Self.address(selector, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(self, &addr, queue) { _, _ in handler() }
    }

    static var defaultOutput: AudioObjectID? {
        guard let id = system.read(kAudioHardwarePropertyDefaultOutputDevice, default: AudioObjectID(0)), id != 0 else { return nil }
        return id
    }
}
