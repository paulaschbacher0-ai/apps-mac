import AudioToolbox
import CoreAudio
import Foundation
import os

private let log = Logger(subsystem: "local.dynamicisland.mac", category: "audio")

enum Tone: Int, Codable, CaseIterable {
    case normal, bass, voice
    var label: String { ["Normal", "Basses", "Voix"][rawValue] }
    var symbol: String { ["slider.horizontal.3", "speaker.wave.3.fill", "person.wave.2.fill"][rawValue] }
}

struct Biquad {
    var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0

    static func lowShelf(_ f: Double, gain dB: Double, rate: Double) -> Biquad {
        let A = pow(10, dB / 40), w = 2 * Double.pi * f / rate
        let c = cos(w), alpha = sin(w) / 2 * 2.0.squareRoot(), s = 2 * A.squareRoot() * alpha
        let a0 = (A + 1) + (A - 1) * c + s
        return Biquad(b0: Float(A * ((A + 1) - (A - 1) * c + s) / a0),
                      b1: Float(2 * A * ((A - 1) - (A + 1) * c) / a0),
                      b2: Float(A * ((A + 1) - (A - 1) * c - s) / a0),
                      a1: Float(-2 * ((A - 1) + (A + 1) * c) / a0),
                      a2: Float(((A + 1) + (A - 1) * c - s) / a0))
    }

    static func peak(_ f: Double, gain dB: Double, q: Double, rate: Double) -> Biquad {
        let A = pow(10, dB / 40), w = 2 * Double.pi * f / rate
        let c = cos(w), alpha = sin(w) / (2 * q), a0 = 1 + alpha / A
        return Biquad(b0: Float((1 + alpha * A) / a0), b1: Float(-2 * c / a0), b2: Float((1 - alpha * A) / a0),
                      a1: Float(-2 * c / a0), a2: Float((1 - alpha / A) / a0))
    }
}

/// État partagé avec le fil audio temps réel : mémoire brute, sans allocation ni verrou.
private struct DSP {
    var target: Float = 1
    var current: Float = 1
    var tone: Int32 = 0
    var heard: Int32 = 0
    var active: Int32 = 0
    var probe: Int32 = 0
    var bass = Biquad()
    var voiceLow = Biquad()
    var voicePeak = Biquad()
    // z1/z2 pour deux filtres et deux canaux
    var z = (SIMD2<Float>.zero, SIMD2<Float>.zero, SIMD2<Float>.zero, SIMD2<Float>.zero)
}

@inline(__always) private func run(_ f: Biquad, _ x: Float, _ z: inout SIMD2<Float>) -> Float {
    let y = f.b0 * x + z.x
    z.x = f.b1 * x - f.a1 * y + z.y
    z.y = f.b2 * x - f.a2 * y
    return y
}

/// Laisse le signal intact sous 0,9 puis l'arrondit, pour éviter la saturation au-delà de 100 %.
@inline(__always) private func limit(_ x: Float) -> Float {
    let a = abs(x)
    if a <= 0.9 { return x }
    let over = (a - 0.9) / 0.1
    return (0.9 + 0.1 * over / (1 + over)) * (x < 0 ? -1 : 1)
}

/// Intercepte le son d'une app, le modifie, puis le renvoie vers la sortie audio.
final class TapEngine {
    let processes: [AudioObjectID]
    let isProbe: Bool
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let dsp: UnsafeMutablePointer<DSP>

    var heardSignal: Bool { dsp.pointee.heard != 0 }
    /// Vrai si du son est passé depuis le dernier appel.
    func takeActivity() -> Bool {
        defer { dsp.pointee.active = 0 }
        return dsp.pointee.active != 0
    }

    /// `probe` : écoute seulement, sans couper l'app. Sert à vérifier l'autorisation,
    /// car sans elle macOS fournit du silence et l'app deviendrait muette.
    init?(processes: [AudioObjectID], device: AudioObjectID, gain: Float, tone: Tone, probe: Bool) {
        self.processes = processes
        self.isProbe = probe
        dsp = .allocate(capacity: 1)
        dsp.initialize(to: DSP())
        guard let uid = device.readString(kAudioDevicePropertyDeviceUID) else { return nil }
        let rate = device.read(kAudioDevicePropertyNominalSampleRate, default: Float64(48000)) ?? 48000
        dsp.pointee.bass = .lowShelf(130, gain: 8, rate: rate)
        dsp.pointee.voiceLow = .lowShelf(220, gain: -9, rate: rate)
        dsp.pointee.voicePeak = .peak(2600, gain: 6, q: 0.8, rate: rate)
        dsp.pointee.probe = probe ? 1 : 0
        dsp.pointee.current = gain
        update(gain: gain, tone: tone)

        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.name = "Dynamic Island"
        description.isPrivate = true
        description.muteBehavior = probe ? .unmuted : .mutedWhenTapped
        let tapStatus = AudioHardwareCreateProcessTap(description, &tapID)
        guard tapStatus == noErr else { log.error("création du tap refusée : \(tapStatus)"); return nil }

        let config: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Dynamic Island",
            kAudioAggregateDeviceUIDKey: "local.dynamicisland." + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: uid,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uid]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString,
                                               kAudioSubTapDriftCompensationKey: true]],
        ]
        let deviceStatus = AudioHardwareCreateAggregateDevice(config as CFDictionary, &aggregateID)
        guard deviceStatus == noErr else { log.error("périphérique refusé : \(deviceStatus)"); return nil }

        let state = dsp
        let status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, nil) { _, input, _, output, _ in
            TapEngine.render(state, input, output)
        }
        guard status == noErr else { log.error("IOProc refusé : \(status)"); return nil }
        let startStatus = AudioDeviceStart(aggregateID, procID)
        guard startStatus == noErr else { log.error("démarrage refusé : \(startStatus)"); return nil }
        log.notice("moteur démarré, vérification=\(probe), processus=\(processes.count)")
    }

    func update(gain: Float, tone: Tone) {
        dsp.pointee.target = gain
        dsp.pointee.tone = Int32(tone.rawValue)
    }

    private static func render(_ s: UnsafeMutablePointer<DSP>, _ input: UnsafePointer<AudioBufferList>,
                               _ output: UnsafeMutablePointer<AudioBufferList>) {
        let ins = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outs = UnsafeMutableAudioBufferListPointer(output)
        for b in outs { if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) } }
        // Les flux d'entrée du périphérique passent en premier : celui de l'app est le dernier.
        guard ins.count > 0, let src = ins[ins.count - 1].mData?.assumingMemoryBound(to: Float.self) else { return }
        let inCh = max(1, Int(ins[ins.count - 1].mNumberChannels))
        let inFrames = Int(ins[ins.count - 1].mDataByteSize) / (4 * inCh)

        if s.pointee.active == 0 {
            for i in 0..<(inFrames * inCh) where src[i] != 0 { s.pointee.heard = 1; s.pointee.active = 1; break }
        }
        if s.pointee.probe != 0 { return }
        guard outs.count > 0, let first = outs[0].mData?.assumingMemoryBound(to: Float.self) else { return }

        let ch0 = max(1, Int(outs[0].mNumberChannels))
        let frames = min(inFrames, Int(outs[0].mDataByteSize) / (4 * ch0))
        // Sortie entrelacée, ou un tampon par canal.
        let planarRight = ch0 == 1 && outs.count > 1 ? outs[1].mData?.assumingMemoryBound(to: Float.self) : nil
        let target = s.pointee.target, tone = s.pointee.tone
        var gain = s.pointee.current
        for i in 0..<frames {
            gain += (target - gain) * 0.002 // ~10 ms : pas de clic pendant le glissement
            var l = src[i * inCh], r = inCh > 1 ? src[i * inCh + 1] : src[i * inCh]
            if tone == 1 {
                l = run(s.pointee.bass, l, &s.pointee.z.0); r = run(s.pointee.bass, r, &s.pointee.z.1)
            } else if tone == 2 {
                l = run(s.pointee.voicePeak, run(s.pointee.voiceLow, l, &s.pointee.z.0), &s.pointee.z.2)
                r = run(s.pointee.voicePeak, run(s.pointee.voiceLow, r, &s.pointee.z.1), &s.pointee.z.3)
            }
            l = limit(l * gain); r = limit(r * gain)
            if ch0 > 1 {
                first[i * ch0] = l; first[i * ch0 + 1] = r
            } else if let planarRight {
                first[i] = l; planarRight[i] = r
            } else {
                first[i] = (l + r) / 2
            }
        }
        s.pointee.current = gain
    }

    deinit {
        if aggregateID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        dsp.deinitialize(count: 1)
        dsp.deallocate()
    }
}
