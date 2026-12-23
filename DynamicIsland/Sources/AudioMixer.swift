import AppKit
import AudioToolbox
import CoreAudio

struct AppSound: Codable, Equatable {
    var volume: Float = 1
    var muted = false
    var tone = Tone.normal
    var gain: Float { muted ? 0 : volume }
    var isNeutral: Bool { volume == 1 && !muted && tone == .normal }
}

struct AudioApp: Identifiable, Equatable {
    let id: String
    let name: String
    let icon: NSImage
    let processes: [AudioObjectID]
    let playing: Bool
    static func == (a: Self, b: Self) -> Bool {
        a.id == b.id && a.processes == b.processes && a.playing == b.playing
    }
}

/// Liste les apps qui utilisent le son et applique un réglage à chacune.
final class AudioMixer: ObservableObject {
    @Published private(set) var apps: [AudioApp] = []
    @Published private(set) var sounds: [String: AppSound] = [:]
    @Published private(set) var micApp: String?
    @Published private(set) var needsPermission = false
    @Published private(set) var masterVolume: Float = 0
    @Published private(set) var masterAvailable = false
    @Published private(set) var outputName = ""
    var onBluetoothOutput: ((String) -> Void)?

    // Tout ce qui suit n'est touché que depuis `queue`.
    private let queue = DispatchQueue(label: "mixer", qos: .userInitiated)
    private var engines: [String: TapEngine] = [:]
    private var wanted: [String: AppSound] = [:]
    private var known: [AudioApp] = []
    private var icons: [String: NSImage] = [:]
    private var neutralSince: [String: Date] = [:]
    private var silentSince: [String: Date] = [:]
    private var lastActive: [String: Date] = [:]
    private var watchedDevices = Set<AudioObjectID>()
    private var authorized = false
    private var device: AudioObjectID = 0
    private var timer: DispatchSourceTimer?

    private typealias ResponsibleFn = @convention(c) (pid_t) -> pid_t
    /// Rattache les processus auxiliaires (onglets Safari, Chrome Helper…) à leur app.
    private static let responsible: ResponsibleFn? = {
        guard let p = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(p, to: ResponsibleFn.self)
    }()

    func start() {
        if let data = UserDefaults.standard.data(forKey: "sounds"),
           let saved = try? JSONDecoder().decode([String: AppSound].self, from: data) { sounds = saved }
        let saved = sounds
        queue.async { [self] in
            wanted = saved
            deviceChanged(announce: false)
            AudioObjectID.system.listen(kAudioHardwarePropertyDefaultOutputDevice, queue: queue) { [weak self] in
                self?.deviceChanged(announce: true)
            }
            AudioObjectID.system.listen(kAudioHardwarePropertyProcessObjectList, queue: queue) { [weak self] in self?.refresh() }
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: 1, leeway: .milliseconds(200))
            t.setEventHandler { [weak self] in self?.refresh() }
            t.resume()
            timer = t
        }
    }

    func stop() { queue.sync { timer?.cancel(); engines.removeAll() } }

    func sound(_ id: String) -> AppSound { sounds[id] ?? AppSound() }

    func set(_ id: String, _ change: (inout AppSound) -> Void) {
        var s = sound(id)
        change(&s)
        sounds[id] = s.isNeutral ? nil : s
        let all = sounds
        if let data = try? JSONEncoder().encode(all) { UserDefaults.standard.set(data, forKey: "sounds") }
        queue.async { [self] in
            wanted = all
            engines[id]?.update(gain: s.gain, tone: s.tone)
            syncEngines()
        }
    }

    func setMaster(_ v: Float) {
        masterVolume = v
        queue.async { [self] in
            device.write(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, v, scope: kAudioObjectPropertyScopeOutput)
            if v > 0 { device.write(kAudioDevicePropertyMute, UInt32(0), scope: kAudioObjectPropertyScopeOutput) }
        }
    }

    // MARK: - File audio

    private func deviceChanged(announce: Bool) {
        guard let id = AudioObjectID.defaultOutput, id != device else { return }
        device = id
        engines.removeAll()
        if watchedDevices.insert(id).inserted {
            // Changement de fréquence (ex. micro des AirPods activé) : il faut tout reconstruire.
            id.listen(kAudioDevicePropertyNominalSampleRate, queue: queue) { [weak self] in
                self?.engines.removeAll()
                self?.syncEngines()
            }
        }
        let name = id.readString(kAudioObjectPropertyName) ?? "Sortie audio"
        let transport = id.read(kAudioDevicePropertyTransportType, default: UInt32(0)) ?? 0
        let bluetooth = transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
        DispatchQueue.main.async { [self] in
            outputName = name
            if announce && bluetooth { onBluetoothOutput?(name) }
        }
        refresh()
    }

    private func refresh() {
        let me = getpid()
        var groups: [pid_t: (ids: [AudioObjectID], playing: Bool)] = [:]
        var mic: String?
        for obj in AudioObjectID.system.readIDs(kAudioHardwarePropertyProcessObjectList) {
            guard let pid = obj.read(kAudioProcessPropertyPID, default: pid_t(0)), pid > 0, pid != me else { continue }
            var owner = Self.responsible?(pid) ?? pid
            if owner <= 0 { owner = pid }
            if owner == me { continue }
            let out = (obj.read(kAudioProcessPropertyIsRunningOutput, default: UInt32(0)) ?? 0) != 0
            var g = groups[owner] ?? ([], false)
            g.ids.append(obj)
            g.playing = g.playing || out
            groups[owner] = g
            if mic == nil, (obj.read(kAudioProcessPropertyIsRunningInput, default: UInt32(0)) ?? 0) != 0,
               let app = NSRunningApplication(processIdentifier: owner), app.activationPolicy == .regular {
                mic = app.localizedName
            }
        }
        var list: [AudioApp] = []
        for (pid, g) in groups {
            guard let app = NSRunningApplication(processIdentifier: pid), let bundle = app.bundleIdentifier,
                  app.activationPolicy == .regular || (g.playing && app.bundleURL?.pathExtension == "app") else { continue }
            let icon = icons[bundle] ?? app.icon ?? NSImage()
            icons[bundle] = icon
            list.append(AudioApp(id: bundle, name: app.localizedName ?? bundle, icon: icon,
                                 processes: g.ids.sorted(), playing: g.playing))
        }
        // Une app lancée deux fois ne doit apparaître qu'une fois.
        list = Dictionary(grouping: list, by: \.id).values.map { same in
            same.count == 1 ? same[0] : AudioApp(id: same[0].id, name: same[0].name, icon: same[0].icon,
                                                 processes: same.flatMap(\.processes).sorted(),
                                                 playing: same.contains(where: \.playing))
        }
        list.sort { ($0.playing ? 0 : 1, $0.name.lowercased()) < ($1.playing ? 0 : 1, $1.name.lowercased()) }
        known = list
        reviveStuckEngines()
        syncEngines()

        let volume = device.read(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, default: Float(0), scope: kAudioObjectPropertyScopeOutput)
        let muted = (device.read(kAudioDevicePropertyMute, default: UInt32(0), scope: kAudioObjectPropertyScopeOutput) ?? 0) != 0
        let blocked = silentSince.values.contains { Date().timeIntervalSince($0) > 3 }
        DispatchQueue.main.async { [self] in
            if apps != list { apps = list }
            if micApp != mic { micApp = mic }
            if needsPermission != blocked { needsPermission = blocked }
            if masterAvailable != (volume != nil) { masterAvailable = volume != nil }
            let v = muted ? 0 : (volume ?? 0)
            if NSEvent.pressedMouseButtons == 0, abs(v - masterVolume) > 0.004 { masterVolume = v }
        }
    }

    /// macOS livre parfois du silence alors que l'app joue : seule une reconstruction complète le corrige.
    private func reviveStuckEngines() {
        guard authorized else { return }
        for app in known {
            guard let engine = engines[app.id] else { lastActive[app.id] = nil; continue }
            if engine.takeActivity() || !app.playing { lastActive[app.id] = Date() }
            let last = lastActive[app.id] ?? Date()
            lastActive[app.id] = last
            if Date().timeIntervalSince(last) > 8 { engines[app.id] = nil; lastActive[app.id] = Date().addingTimeInterval(20) }
        }
    }

    private func syncEngines() {
        if !authorized, engines.values.contains(where: { $0.isProbe && $0.heardSignal }) {
            authorized = true
            NSLog("Dynamic Island : autorisation audio confirmée")
            engines.removeAll()
            silentSince.removeAll()
        }
        var alive = Set<String>()
        for app in known {
            let s = wanted[app.id] ?? AppSound()
            if s.isNeutral {
                // Petit délai : traverser 100 % en glissant ne doit pas couper le traitement.
                guard engines[app.id] != nil else { continue }
                let since = neutralSince[app.id] ?? Date()
                neutralSince[app.id] = since
                if Date().timeIntervalSince(since) > 1.5 { continue }
            } else {
                neutralSince[app.id] = nil
                guard app.playing || engines[app.id] != nil else { continue }
            }
            alive.insert(app.id)
            if engines[app.id]?.processes != app.processes {
                engines[app.id] = nil
                engines[app.id] = TapEngine(processes: app.processes, device: device, gain: s.gain, tone: s.tone, probe: !authorized)
            }
            if app.playing, !authorized, engines[app.id]?.heardSignal != true {
                silentSince[app.id] = silentSince[app.id] ?? Date()
            } else {
                silentSince[app.id] = nil
            }
        }
        for id in engines.keys where !alive.contains(id) { engines[id] = nil; neutralSince[id] = nil }
        for id in silentSince.keys where !alive.contains(id) { silentSince[id] = nil }
    }
}
