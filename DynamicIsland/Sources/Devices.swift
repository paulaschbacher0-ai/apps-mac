import CoreBluetooth
import Foundation
import os

private let log = Logger(subsystem: "local.dynamicisland.mac", category: "appareils")

struct Headphones: Equatable {
    var name: String
    var left: Int?, right: Int?, box: Int?, main: Int?
    var lowest: Int? { [left, right, main].compactMap { $0 }.min() }
}

struct Phone: Equatable {
    var level: Int?
    var charging = false
}

/// Batterie des écouteurs connectés au Mac, et de l'iPhone par Bluetooth.
final class Devices: NSObject, ObservableObject {
    @Published private(set) var headphones: Headphones?
    @Published private(set) var hasAirPods = false
    /// Nil si aucun iPhone n'est jumelé à ce Mac.
    @Published private(set) var phone: Phone?
    @Published private(set) var phoneNote = "Recherche…"

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var phoneNames = Set<String>()
    private var refused = false
    private var lastRefresh = Date.distantPast
    private var lastPhoneRead = Date.distantPast
    private var lastAttempt = Date.distantPast
    private let queue = DispatchQueue(label: "devices", qos: .utility)

    private static let batteryService = CBUUID(string: "180F"), level = CBUUID(string: "2A19"), power = CBUUID(string: "2A1A")

    func start() {
        refresh(force: true)
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.refresh(force: true) }.tolerance = 10
    }

    func refresh(force: Bool = false, then done: (() -> Void)? = nil) {
        guard force || Date().timeIntervalSince(lastRefresh) > 15 else { done?(); return }
        lastRefresh = Date()
        queue.async {
            let (found, airpods, names) = Self.readBluetooth()
            DispatchQueue.main.async { [self] in
                if headphones != found { headphones = found }
                if hasAirPods != airpods { hasAirPods = airpods }
                phoneNames = names
                if names.isEmpty { phone = nil } else {
                    if phone == nil { phone = Phone() }
                    // Au-delà de 15 minutes sans nouvelles, le niveau n'est plus fiable.
                    if phone?.level != nil, Date().timeIntervalSince(lastPhoneRead) > 900 { phone = Phone(); phoneNote = "Hors de portée" }
                    readPhone()
                }
                done?()
            }
        }
    }

    private static func readBluetooth() -> (Headphones?, Bool, Set<String>) {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        p.arguments = ["SPBluetoothDataType", "-json"]
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return (nil, false, []) }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return parse(data)
    }

    static func parse(_ data: Data) -> (Headphones?, Bool, Set<String>) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let info = (root["SPBluetoothDataType"] as? [[String: Any]])?.first else { return (nil, false, []) }
        let list = { (k: String) in (info[k] as? [[String: [String: Any]]] ?? []).flatMap { $0.map { ($0.key, $0.value) } } }
        let connected = list("device_connected"), all = connected + list("device_not_connected")
        var found: Headphones?
        for (name, d) in connected {
            let level = { (k: String) in (d["device_batteryLevel" + k] as? String).flatMap { Int($0.filter(\.isNumber)) } }
            let h = Headphones(name: name, left: level("Left"), right: level("Right"), box: level("Case"), main: level("Main"))
            let audio = ["Headphones", "Headset"].contains(d["device_minorType"] as? String ?? "") || h.left != nil || h.right != nil
            if audio, h.lowest != nil { found = h; break }
        }
        return (found, all.contains { $0.0.localizedCaseInsensitiveContains("airpods") },
                Set(all.map(\.0).filter { $0.localizedCaseInsensitiveContains("iphone") }))
    }

    // MARK: - iPhone

    /// Seul un iPhone déjà jumelé à ce Mac est contacté, jamais ceux des voisins.
    private func readPhone() {
        guard !refused, Bundle.main.object(forInfoDictionaryKey: "NSBluetoothAlwaysUsageDescription") != nil else { return }
        guard let central else { self.central = CBCentralManager(delegate: self, queue: .main); return }
        guard central.state == .poweredOn, Date().timeIntervalSince(lastAttempt) > 50 else { return }
        lastAttempt = Date()
        if let peripheral { central.cancelPeripheralConnection(peripheral) }
        peripheral = nil
        if let known = central.retrieveConnectedPeripherals(withServices: [Self.batteryService]).first(where: isMine) { connect(known); return }
        if let id = UserDefaults.standard.string(forKey: "phone").flatMap(UUID.init),
           let known = central.retrievePeripherals(withIdentifiers: [id]).first, isMine(known) { connect(known); return }
        central.scanForPeripherals(withServices: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
            guard let self, central.isScanning else { return }
            central.stopScan()
            log.notice("iPhone non détecté")
            if self.phone?.level == nil { self.phoneNote = "Hors de portée" }
        }
    }

    private func isMine(_ p: CBPeripheral) -> Bool { p.name.map(phoneNames.contains) ?? false }

    private func connect(_ p: CBPeripheral) {
        central?.stopScan()
        peripheral = p
        p.delegate = self
        central?.connect(p)
    }
}

extension Devices: CBCentralManagerDelegate, CBPeripheralDelegate {
    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        log.notice("Bluetooth : état \(c.state.rawValue)")
        switch c.state {
        case .poweredOn: readPhone()
        case .unauthorized: phoneNote = "Accès refusé"
        case .poweredOff: phoneNote = "Bluetooth coupé"
        default: break
        }
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        if peripheral == nil, isMine(p) { connect(p) }
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        log.notice("iPhone joint")
        p.discoverServices([Self.batteryService])
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        log.error("connexion iPhone : \(error?.localizedDescription ?? "échec", privacy: .public)")
        UserDefaults.standard.removeObject(forKey: "phone")
        peripheral = nil
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard let s = p.services?.first(where: { $0.uuid == Self.batteryService }) else {
            log.error("service batterie absent"); phoneNote = "Indisponible"; return
        }
        p.discoverCharacteristics([Self.level, Self.power], for: s)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        s.characteristics?.forEach { p.readValue(for: $0) }
        // Le temps de lire, puis on libère la liaison pour économiser l'iPhone.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.central?.cancelPeripheralConnection(p) }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        if let error {
            log.error("lecture iPhone : \(error.localizedDescription, privacy: .public)")
            // Ne pas insister : chaque essai pourrait afficher une demande sur l'iPhone.
            if ch.uuid == Self.level, (error as? CBATTError) != nil { refused = true; phoneNote = "Jumelage requis" }
            return
        }
        guard let byte = ch.value?.first else { return }
        var now = phone ?? Phone()
        if ch.uuid == Self.level {
            now.level = min(100, Int(byte))
            lastPhoneRead = Date()
            UserDefaults.standard.set(p.identifier.uuidString, forKey: "phone")
            log.notice("batterie iPhone lue")
        } else if ch.uuid == Self.power {
            now.charging = (byte >> 4) & 3 == 3
        }
        phone = now
    }
}

#if DEBUG
extension Devices {
    /// Passe par le vrai décodage, avec des niveaux fictifs.
    func simulate() {
        let json = #"{"SPBluetoothDataType":[{"device_connected":[{"AirPods Pro":{"device_minorType":"Headphones","device_batteryLevelLeft":"85%","device_batteryLevelRight":"15%","device_batteryLevelCase":"60%"}}],"device_not_connected":[{"iPhone":{}}]}]}"#
        let (h, a, n) = Self.parse(Data(json.utf8))
        headphones = h; hasAirPods = a
        if !n.isEmpty { phone = Phone(level: 72, charging: true) }
    }
}
#endif
