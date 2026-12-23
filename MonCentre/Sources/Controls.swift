import AppKit
import AudioToolbox
import CoreAudio
import CoreWLAN
import IOKit.pwr_mgt

/// Fonctions de macOS sans API publique. Si une mise à jour en retire une, le réglage disparaît sans planter.
private enum Hidden {
    static func function<T>(_ framework: String, _ name: String, as: T.Type) -> T? {
        guard let h = dlopen(framework, RTLD_NOW), let p = dlsym(h, name) else { return nil }
        return unsafeBitCast(p, to: T.self)
    }
    private static let priv = "/System/Library/PrivateFrameworks/"
    static let getLight = function(priv + "DisplayServices.framework/DisplayServices", "DisplayServicesGetBrightness",
                                   as: (@convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32).self)
    static let setLight = function(priv + "DisplayServices.framework/DisplayServices", "DisplayServicesSetBrightness",
                                   as: (@convention(c) (CGDirectDisplayID, Float) -> Int32).self)
    static let getDark = function(priv + "SkyLight.framework/SkyLight", "SLSGetAppearanceThemeLegacy", as: (@convention(c) () -> Bool).self)
    static let setDark = function(priv + "SkyLight.framework/SkyLight", "SLSSetAppearanceThemeLegacy", as: (@convention(c) (Bool) -> Void).self)
    static let getBluetooth = function("/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth", "IOBluetoothPreferenceGetControllerPowerState",
                                       as: (@convention(c) () -> Int32).self)
    static let setBluetooth = function("/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth", "IOBluetoothPreferenceSetControllerPowerState",
                                       as: (@convention(c) (Int32) -> Void).self)
    static let lock = function(priv + "login.framework/login", "SACLockScreenImmediate", as: (@convention(c) () -> Int32).self)

    /// Night Shift
    static let night: NSObject? = {
        guard dlopen(priv + "CoreBrightness.framework/CoreBrightness", RTLD_NOW) != nil,
              let c = NSClassFromString("CBBlueLightClient") as? NSObject.Type else { return nil }
        let o = c.init()
        return o.responds(to: NSSelectorFromString("setEnabled:")) && o.responds(to: NSSelectorFromString("getBlueLightStatus:")) ? o : nil
    }()
    static func nightOn() -> Bool {
        guard let night else { return false }
        let sel = NSSelectorFromString("getBlueLightStatus:")
        let f = unsafeBitCast(night.method(for: sel), to: (@convention(c) (NSObject, Selector, UnsafeMutableRawPointer) -> Bool).self)
        // Structure privée : on réserve large et on ne lit que le deuxième booléen, « activé ».
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: 128, alignment: 8)
        defer { buffer.deallocate() }
        memset(buffer, 0, 128)
        return f(night, sel, buffer) && buffer.load(fromByteOffset: 1, as: UInt8.self) != 0
    }
    static func setNight(_ on: Bool) {
        guard let night else { return }
        let sel = NSSelectorFromString("setEnabled:")
        _ = unsafeBitCast(night.method(for: sel), to: (@convention(c) (NSObject, Selector, Bool) -> Bool).self)(night, sel, on)
    }
}

struct Output: Identifiable, Equatable {
    let id: AudioObjectID
    let name: String
    let symbol: String
}

final class Controls: ObservableObject {
    @Published private(set) var light: Double?
    @Published private(set) var volume: Double?
    @Published private(set) var muted = false
    @Published private(set) var outputs: [Output] = []
    @Published private(set) var output: AudioObjectID = 0
    @Published private(set) var wifi = false
    @Published private(set) var wifiDetail = ""
    @Published private(set) var bluetooth = false
    @Published private(set) var bluetoothDetail = "En attente d’autorisation"
    @Published private(set) var dark = false
    @Published private(set) var night = false
    @Published private(set) var awake = false
    let battery = Battery()
    let hasNight = Hidden.night != nil
    let hasDark = Hidden.setDark != nil && Hidden.getDark != nil
    let hasLock = Hidden.lock != nil

    private let queue = DispatchQueue(label: "controls", qos: .userInitiated)
    private let bluetoothQueue = DispatchQueue(label: "bluetooth", qos: .userInitiated)
    private var readingBluetooth = false
    private var bluetoothKnown = false
    private var timer: Timer?
    private var assertion: IOPMAssertionID = 0
    /// Après un geste, on ignore brièvement l'état lu : le système met un instant à suivre.
    private var touched = Date.distantPast

    func start() { battery.start() }

    func panelOpened() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in self?.refresh() }
    }
    func panelClosed() { timer?.invalidate(); timer = nil }

    func refresh() {
        guard NSEvent.pressedMouseButtons == 0, Date().timeIntervalSince(touched) > 1.2 else { return }
        queue.async { [self] in
            var b: Float = 0
            let light = Hidden.getLight?(CGMainDisplayID(), &b) == 0 ? Double(b) : nil
            let device = AudioObjectID.defaultOutput ?? 0
            let v = device.read(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, default: Float(0), scope: kAudioObjectPropertyScopeOutput)
            let m = (device.read(kAudioDevicePropertyMute, default: UInt32(0), scope: kAudioObjectPropertyScopeOutput) ?? 0) != 0
            let outs = Self.readOutputs()
            let w = CWWiFiClient.shared().interface()
            let on = w?.powerOn() ?? false, signal = w?.rssiValue() ?? 0
            let detail = !on ? "Désactivé" : signal == 0 ? "Non connecté" : signal > -60 ? "Signal excellent" : signal > -72 ? "Bon signal" : "Signal faible"
            let dark = Hidden.getDark?() ?? false, night = Hidden.nightOn()
            DispatchQueue.main.async { [self] in
                if self.light != light { self.light = light }
                let nv = v.map(Double.init)
                if volume != nv { volume = nv }
                if muted != m { muted = m }
                if outputs != outs { outputs = outs }
                if output != device { output = device }
                if wifi != on { wifi = on }
                if wifiDetail != detail { wifiDetail = detail }
                if self.dark != dark { self.dark = dark }
                if self.night != night { self.night = night }
            }
        }
        // À part : cet appel reste bloqué tant que la demande d'autorisation est affichée.
        guard !readingBluetooth else { return }
        readingBluetooth = true
        bluetoothQueue.async { [self] in
            let on = Hidden.getBluetooth?() == 1
            DispatchQueue.main.async { [self] in
                readingBluetooth = false; bluetoothKnown = true
                if Date().timeIntervalSince(touched) > 1.2, bluetooth != on { bluetooth = on }
                updateBluetoothDetail()
            }
        }
    }

    private static func readOutputs() -> [Output] {
        AudioObjectID.system.readIDs(kAudioHardwarePropertyDevices).compactMap { id in
            var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size > 0, let name = id.readString(kAudioObjectPropertyName) else { return nil }
            let t = id.read(kAudioDevicePropertyTransportType, default: UInt32(0)) ?? 0
            let symbol: String
            switch t {
            case kAudioDeviceTransportTypeBuiltIn: symbol = "laptopcomputer"
            case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: symbol = name.localizedCaseInsensitiveContains("airpods") ? "airpodspro" : "headphones"
            case kAudioDeviceTransportTypeAirPlay: symbol = "airplayaudio"
            case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: symbol = "tv"
            case kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeVirtual: return nil
            default: symbol = "hifispeaker.fill"
            }
            return Output(id: id, name: name, symbol: symbol)
        }
    }

    private func updateBluetoothDetail() {
        let d = !bluetoothKnown ? "En attente d’autorisation" : bluetooth ? "Activé" : "Désactivé"
        if bluetoothDetail != d { bluetoothDetail = d }
    }

    // MARK: - Actions

    func setLight(_ v: Double) {
        light = v; touched = Date()
        queue.async { _ = Hidden.setLight?(CGMainDisplayID(), Float(v)) }
    }
    func setVolume(_ v: Double) {
        volume = v; muted = v == 0; touched = Date()
        let d = output, off: UInt32 = v == 0 ? 1 : 0
        queue.async {
            d.write(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, Float(v), scope: kAudioObjectPropertyScopeOutput)
            d.write(kAudioDevicePropertyMute, off, scope: kAudioObjectPropertyScopeOutput)
        }
    }
    func toggleMute() {
        muted.toggle(); touched = Date()
        let d = output, m: UInt32 = muted ? 1 : 0
        queue.async { d.write(kAudioDevicePropertyMute, m, scope: kAudioObjectPropertyScopeOutput) }
    }
    func select(_ o: Output) {
        output = o.id
        queue.async { AudioObjectID.system.write(kAudioHardwarePropertyDefaultOutputDevice, o.id) }
    }
    func toggleWifi() {
        let on = !wifi
        wifi = on; wifiDetail = on ? "Connexion…" : "Désactivé"; touched = Date()
        queue.async { do { try CWWiFiClient.shared().interface()?.setPower(on) } catch { DispatchQueue.main.async { NSSound.beep() } } }
    }
    func toggleBluetooth() {
        guard bluetoothKnown else { return }
        bluetooth.toggle(); touched = Date()
        updateBluetoothDetail()
        let on: Int32 = bluetooth ? 1 : 0
        bluetoothQueue.async { Hidden.setBluetooth?(on) }
    }
    func toggleDark() { dark.toggle(); touched = Date(); Hidden.setDark?(dark) }
    func toggleNight() { night.toggle(); touched = Date(); Hidden.setNight(night) }
    func toggleAwake() {
        if awake { IOPMAssertionRelease(assertion); awake = false; return }
        awake = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                            "Mon Centre : écran allumé" as CFString, &assertion) == kIOReturnSuccess
    }
    func lock() { _ = Hidden.lock?() }
    func capture() { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Screenshot.app")) }
    /// Sélection à la souris, comme ⇧⌘4 : l'image va dans le dossier de captures habituel et dans le presse-papiers.
    func captureZone() {
        // macOS exige cet accord une fois, sinon l'image ne montrerait que le fond d'écran.
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else { return }
        let set = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location").map { ($0 as NSString).expandingTildeInPath }
        let folder = set.flatMap { FileManager.default.fileExists(atPath: $0) ? URL(fileURLWithPath: $0) : nil }
            ?? FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'à' HH.mm.ss"
        let file = folder.appendingPathComponent("Capture de zone \(f.string(from: Date())).png")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-i", file.path]
        p.terminationHandler = { _ in
            // Pas de fichier : la sélection a été annulée avec Échap.
            guard let image = NSImage(contentsOf: file) else { return }
            DispatchQueue.main.async {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([image])
            }
        }
        do { try p.run() } catch { NSSound.beep() }
    }
    func settings(_ pane: String) { if let u = URL(string: "x-apple.systempreferences:" + pane) { NSWorkspace.shared.open(u) } }
}
