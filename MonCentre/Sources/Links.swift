import AppKit
import CoreLocation
import CoreWLAN
import IOBluetooth

struct Network: Identifiable, Equatable {
    let name: String
    let signal: Int
    let known: Bool, open: Bool, enterprise: Bool, current: Bool
    var id: String { name }
    /// Pour le dessin des ondes, de 0 à 1.
    var strength: Double { signal > -60 ? 1 : signal > -72 ? 0.6 : 0.3 }
}

struct Device: Identifiable, Equatable {
    let address: String, name: String, symbol: String
    let connected: Bool
    let battery: String?
    var id: String { address }
}

/// Réseaux Wi-Fi à portée et appareils Bluetooth jumelés. Ne travaille que panneau ouvert.
final class Links: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var networks: [Network] = []
    @Published private(set) var scanning = false
    @Published private(set) var joining: String?
    /// Réseau dont on attend le mot de passe.
    @Published private(set) var asking: String?
    @Published private(set) var problem: String?
    @Published private(set) var needsLocation = false

    @Published private(set) var devices: [Device] = []
    @Published private(set) var devicesRead = false
    @Published private(set) var linking: Set<String> = []
    @Published private(set) var failed: String?

    private let scanQueue = DispatchQueue(label: "wifi.scan", qos: .userInitiated)
    private let joinQueue = DispatchQueue(label: "wifi.join", qos: .userInitiated)
    private let deviceQueue = DispatchQueue(label: "bluetooth.list", qos: .userInitiated)
    private var scanAgain = false
    private var found: [String: CWNetwork] = [:]
    private var readingDevices = false
    private var visible = false
    private var ticks = 0
    private var timer: Timer?
    private lazy var location: CLLocationManager = { let l = CLLocationManager(); l.delegate = self; return l }()

    func opened() {
        visible = true; ticks = 0
        problem = nil; failed = nil
        askLocation()
        showCached(); scan(); readDevices()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.ticks += 1
            self.readDevices()
            if self.ticks % 5 == 0 { self.scan() }
        }
    }
    func closed() { visible = false; timer?.invalidate(); timer = nil; asking = nil }

    // MARK: - Localisation

    /// macOS cache le nom des réseaux tant que la localisation n'est pas permise. La position elle-même n'est jamais lue.
    private func askLocation() {
        switch location.authorizationStatus {
        case .notDetermined: needsLocation = true; location.requestWhenInUseAuthorization()
        case .denied, .restricted: needsLocation = true
        default: needsLocation = false
        }
    }
    func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        let missing = m.authorizationStatus != .authorizedAlways
        if needsLocation != missing { needsLocation = missing }
        if !missing, visible {
            // Une recherche lancée avant l'accord revient sans aucun nom : on en refait une derrière.
            scanAgain = scanning
            showCached(); scan()
        }
    }

    // MARK: - Wi-Fi

    private func showCached() {
        joinQueue.async { [weak self] in
            guard let i = CWWiFiClient.shared().interface(), let list = i.cachedScanResults(), !list.isEmpty else { return }
            self?.publish(list, i)
        }
    }

    func scan() {
        guard !scanning, joining == nil else { return }
        scanning = true
        scanQueue.async { [weak self] in
            let i = CWWiFiClient.shared().interface()
            let list = i?.powerOn() == true ? try? i?.scanForNetworks(withSSID: nil) : nil
            if let i, let list { self?.publish(list, i) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.scanning = false
                if self.scanAgain { self.scanAgain = false; self.scan() }
            }
        }
    }

    private func publish(_ list: Set<CWNetwork>, _ i: CWInterface) {
        let known = Set((i.configuration()?.networkProfiles.array as? [CWNetworkProfile] ?? []).compactMap(\.ssid))
        let current = i.ssid()
        // Une box émet souvent plusieurs fois le même nom : on garde le signal le plus fort.
        var best: [String: CWNetwork] = [:]
        for n in list {
            guard let name = n.ssid, !name.isEmpty, !name.hasPrefix("<") else { continue }
            if let b = best[name], b.rssiValue >= n.rssiValue { continue }
            best[name] = n
        }
        let rows = best.map { name, n in
            Network(name: name, signal: n.rssiValue, known: known.contains(name),
                    open: n.supportsSecurity(.none) || n.supportsSecurity(.OWE),
                    enterprise: [.wpaEnterprise, .wpaEnterpriseMixed, .wpa2Enterprise, .wpa3Enterprise, .enterprise].contains { n.supportsSecurity($0) },
                    current: name == current)
        }.sorted {
            // Par paliers de signal, pour que les lignes ne changent pas de place à chaque recherche.
            ($0.current ? 0 : 1, $0.known ? 0 : 1, -$0.strength, $0.name.lowercased()) < ($1.current ? 0 : 1, $1.known ? 0 : 1, -$1.strength, $1.name.lowercased())
        }
        DispatchQueue.main.async { [self] in
            found = best
            if networks != rows { networks = rows }
        }
    }

    /// Vrai si le réseau demande les Réglages (identifiants d'entreprise ou d'école).
    func choose(_ n: Network) -> Bool {
        guard joining == nil, !n.current else { return false }
        problem = nil
        if asking == n.name { asking = nil; return false }
        asking = nil
        if n.known { join(n.name, password: nil, known: true); return false }
        if n.enterprise { return true }
        if n.open { join(n.name, password: nil, known: false) } else { asking = n.name }
        return false
    }

    /// Le mot de passe va directement à macOS : il n'est ni gardé ni écrit nulle part.
    func submit(_ password: String) {
        guard let name = asking, !password.isEmpty else { return }
        join(name, password: password, known: false)
    }

    private func join(_ name: String, password: String?, known: Bool) {
        guard let network = found[name] else { return }
        joining = name; problem = nil
        joinQueue.async { [weak self] in
            var error: String?
            if known {
                // Réseau déjà enregistré : macOS retrouve lui-même le mot de passe.
                error = Self.joinKnown(name) ? nil : "Entre le mot de passe pour te reconnecter"
            } else {
                do { try CWWiFiClient.shared().interface()?.associate(to: network, password: password) }
                catch { _ = error; DispatchQueue.main.async { self?.finish(name, password == nil ? "Connexion impossible" : "Mot de passe refusé ou signal trop faible", ask: password != nil) }; return }
            }
            let ask = known && !network.supportsSecurity(.none)
            DispatchQueue.main.async { self?.finish(name, error, ask: ask) }
        }
    }

    private func finish(_ name: String, _ error: String?, ask: Bool) {
        joining = nil
        problem = error
        asking = error != nil && ask ? name : nil
        if error == nil { showCached(); scan() }
    }

    private static func joinKnown(_ name: String) -> Bool {
        guard let port = CWWiFiClient.shared().interface()?.interfaceName else { return false }
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
        p.arguments = ["-setairportnetwork", port, name]
        p.standardOutput = out; p.standardError = out
        guard (try? p.run()) != nil else { return false }
        // En cas d'échec, la commande l'écrit mais se termine quand même « avec succès ».
        let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        p.waitUntilExit()
        return p.terminationStatus == 0 && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Bluetooth

    func readDevices() {
        guard !readingDevices else { return }
        readingDevices = true
        deviceQueue.async { [weak self] in
            let p = Process(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
            p.arguments = ["SPBluetoothDataType", "-json"]
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            var list: [Device]?
            if (try? p.run()) != nil {
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let first = (root["SPBluetoothDataType"] as? [[String: Any]])?.first {
                    list = Self.parse(first["device_connected"], true) + Self.parse(first["device_not_connected"], false)
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.readingDevices = false
                self.devicesRead = true
                if let list, self.devices != list { self.devices = list }
            }
        }
    }

    private static func parse(_ any: Any?, _ connected: Bool) -> [Device] {
        (any as? [[String: Any]] ?? []).flatMap { $0 }.compactMap { name, value in
            guard let v = value as? [String: Any], let address = v["device_address"] as? String else { return nil }
            let levels = ["device_batteryLevelMain", "device_batteryLevelLeft", "device_batteryLevelRight"].compactMap { v[$0] as? String }
                .compactMap { Int($0.filter(\.isNumber)) }
            return Device(address: address, name: name, symbol: symbol(name, v["device_minorType"] as? String ?? ""),
                          connected: connected, battery: connected ? levels.min().map { "\($0) %" } : nil)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func symbol(_ name: String, _ kind: String) -> String {
        let t = (name + " " + kind).lowercased()
        for (word, symbol) in [("airpods max", "airpodsmax"), ("airpods pro", "airpodspro"), ("airpods", "airpods"), ("iphone", "iphone"), ("ipad", "ipad"),
                               ("watch", "applewatch"), ("macbook", "laptopcomputer"), ("phone", "iphone"), ("keyboard", "keyboard"), ("clavier", "keyboard"),
                               ("mouse", "computermouse"), ("souris", "computermouse"), ("gamepad", "gamecontroller"), ("controller", "gamecontroller"),
                               ("speaker", "hifispeaker"), ("tv", "tv"), ("computer", "desktopcomputer")] where t.contains(word) && !(word == "phone" && t.contains("headphone")) { return symbol }
        return t.contains("head") || t.contains("audio") ? "headphones" : "dot.radiowaves.left.and.right"
    }

    func toggle(_ d: Device) {
        guard !linking.contains(d.id), let device = IOBluetoothDevice(addressString: d.address.replacingOccurrences(of: ":", with: "-")) else { return }
        failed = nil
        linking.insert(d.id)
        if d.connected {
            let r = device.closeConnection()
            settle(d.id, ok: r == kIOReturnSuccess)
        } else if device.openConnection(self) != kIOReturnSuccess { settle(d.id, ok: false) }
        // Certains appareils éteints ne répondent jamais.
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            if self?.linking.contains(d.id) == true { self?.settle(d.id, ok: false) }
        }
    }

    @objc func connectionComplete(_ device: IOBluetoothDevice, status: IOReturn) {
        let address = (device.addressString ?? "").replacingOccurrences(of: "-", with: ":").uppercased()
        DispatchQueue.main.async { [self] in
            if let id = linking.first(where: { $0.uppercased() == address }) { settle(id, ok: status == kIOReturnSuccess) }
        }
    }

    private func settle(_ id: String, ok: Bool) {
        if !ok { failed = id; linking.remove(id); return }
        // Le temps que macOS mette sa liste à jour.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.readDevices()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self?.linking.remove(id) }
        }
    }
}
