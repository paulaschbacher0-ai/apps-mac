import SwiftUI

/// Règles d'Emil Kowalski : sortie plus rapide que l'entrée, rien depuis zéro, pas de rebond sur le fréquent.
enum Motion {
    static let out = (0.23, 1.0, 0.32, 1.0)
    static let enter = Animation.timingCurve(out.0, out.1, out.2, out.3, duration: 0.2)
    static let exit = Animation.timingCurve(out.0, out.1, out.2, out.3, duration: 0.14)
    static let press = Animation.timingCurve(out.0, out.1, out.2, out.3, duration: 0.16)
    static let state = Animation.easeOut(duration: 0.15)
    static let release = Animation.spring(duration: 0.28, bounce: 0.15)
}

final class PanelState: ObservableObject {
    @Published var open = false
    /// Point d'ancrage : l'icône de la barre des menus, en fraction de la largeur.
    @Published var anchor: CGFloat = 0.5
}

struct CentreView: View {
    static let width: CGFloat = 340
    @ObservedObject var state: PanelState
    @ObservedObject var controls: Controls
    @ObservedObject var links: Links
    let close: () -> Void
    /// Sans animation, pour que le panneau n'apparaisse pas sur l'image.
    let closeNow: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.accessibilityReduceTransparency) private var solid

    var body: some View {
        VStack(spacing: 10) {
            if let light = controls.light {
                FillBar(value: light, symbol: light < 0.35 ? "sun.min.fill" : "sun.max.fill", title: "Luminosité") { controls.setLight(max(0.02, $0)) }
            }
            if let volume = controls.volume {
                let v = controls.muted ? 0 : volume
                FillBar(value: v, symbol: v == 0 ? "speaker.slash.fill" : v < 0.4 ? "speaker.wave.1.fill" : "speaker.wave.3.fill", title: "Son",
                        iconLabel: controls.muted ? "Réactiver le son" : "Couper le son", iconAction: controls.toggleMute, change: controls.setVolume)
            }
            if controls.outputs.count > 1 || controls.volume == nil { outputs }

            card {
                SwitchRow(symbol: "wifi", title: "Wi-Fi", detail: controls.wifi ? links.networks.first(where: \.current)?.name ?? controls.wifiDetail : controls.wifiDetail,
                          on: controls.wifi, tint: .blue, toggle: controls.toggleWifi, more: wifiSettings)
                if controls.wifi {
                    WifiList(links: links, settings: wifiSettings) { controls.settings("com.apple.preference.security?Privacy_LocationServices"); close() }
                }
            }
            card {
                SwitchRow(symbol: "dot.radiowaves.left.and.right", title: "Bluetooth", detail: bluetoothDetail, on: controls.bluetooth, tint: .blue,
                          toggle: controls.toggleBluetooth, more: bluetoothSettings)
                if controls.bluetooth { DeviceList(links: links, settings: bluetoothSettings) }
            }

            HStack(alignment: .top, spacing: 0) {
                if controls.hasDark { Quick(symbol: "circle.lefthalf.filled", title: "Sombre", on: controls.dark, tint: .indigo, action: controls.toggleDark) }
                if controls.hasNight { Quick(symbol: "sunset.fill", title: "Nuit", help: "Night Shift", on: controls.night, tint: .orange, action: controls.toggleNight) }
                Quick(symbol: "cup.and.saucer.fill", title: "Éveillé", on: controls.awake, tint: .green, action: controls.toggleAwake)
                Quick(symbol: "rectangle.dashed", title: "Zone", help: "Capturer une zone") { closeNow(); controls.captureZone() }
                Quick(symbol: "camera.viewfinder", title: "Capture", help: "Tous les outils de capture") { closeNow(); controls.capture() }
                if controls.hasLock { Quick(symbol: "lock.fill", title: "Verrou", help: "Verrouiller l’écran") { closeNow(); controls.lock() } }
            }
            .padding(.top, 4)

            Footer(battery: controls.battery, controls: controls, close: close)
        }
        .padding(12)
        .frame(width: Self.width)
        // Transparent mais flouté : on devine le fond sans que son texte se mêle au nôtre.
        .background { Color.clear.glassEffect(.regular.tint(.black.opacity(solid ? 0.85 : 0.3)), in: .rect(cornerRadius: 44)) }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .scaleEffect(state.open || reduce ? 1 : 0.95, anchor: UnitPoint(x: state.anchor, y: 0))
        .opacity(state.open ? 1 : 0)
        .padding(20)
        .fixedSize()
        .ignoresSafeArea()
    }

    private func wifiSettings() { controls.settings("com.apple.wifi-settings-extension"); close() }
    private func bluetoothSettings() { controls.settings("com.apple.BluetoothSettings"); close() }
    private var bluetoothDetail: String {
        guard controls.bluetooth else { return controls.bluetoothDetail }
        let names = links.devices.filter(\.connected).map(\.name)
        return names.isEmpty ? "Aucun appareil connecté" : names.joined(separator: ", ")
    }

    /// Arrondi concentrique : celui du panneau moins la marge.
    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(spacing: 0, content: content)
            .background(RoundedRectangle(cornerRadius: 32, style: .continuous).fill(.white.opacity(0.13)))
            .clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
    }

    private var outputs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(controls.outputs) { o in
                    let on = o.id == controls.output
                    Button { controls.select(o) } label: {
                        Label(o.name, systemImage: o.symbol).font(.system(size: 12, weight: .medium)).lineLimit(1)
                            .foregroundStyle(on ? .black : .white)
                            .padding(.horizontal, 12).frame(height: 30)
                            .background(Capsule().fill(.white.opacity(on ? 1 : 0.1)))
                    }
                    .buttonStyle(Press()).accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .animation(Motion.state, value: controls.output)
    }
}

struct Press: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(Motion.press, value: configuration.isPressed)
    }
}

/// Grande barre dont toute la surface se glisse. Le contenu existe en deux versions, blanche et noire,
/// et la noire est découpée au bord du remplissage : chaque lettre change de couleur au bon endroit.
struct FillBar: View {
    let value: Double
    let symbol: String, title: String
    var iconLabel: String?
    var iconAction: (() -> Void)?
    let change: (Double) -> Void
    @Local private var start: Double?
    @Local private var pull: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height, travel = max(1, w - h)
            ZStack(alignment: .leading) {
                Color.white.opacity(0.16)
                content.foregroundStyle(.white)
                ZStack(alignment: .leading) { Color.white; content.foregroundStyle(.black) }
                    .mask(alignment: .leading) { Capsule().frame(width: h + travel * value) }
            }
            .clipShape(Capsule())
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let onIcon = iconAction != nil && g.startLocation.x < 48
                if start == nil {
                    // Le clic sur l'icône coupe le son ; il faut bouger pour commencer un glissement.
                    guard abs(g.translation.width) > 3 || !onIcon else { return }
                    start = onIcon ? value : (g.startLocation.x - h / 2) / travel
                }
                let raw = (start ?? value) + g.translation.width / travel
                change(min(1, max(0, raw)))
                // Au-delà du bord, la barre résiste au lieu de s'arrêter net.
                let over = (raw < 0 ? raw : max(0, raw - 1)) * travel
                pull = reduce ? 0 : (over < 0 ? -1 : 1) * 8 * (1 - exp(-abs(over) / 60))
            }.onEnded { _ in
                if start == nil { iconAction?() }
                start = nil
                withAnimation(Motion.release) { pull = 0 }
            })
            .scaleEffect(x: 1 + abs(pull) / w, y: 1 - abs(pull) / 260, anchor: pull < 0 ? .trailing : .leading)
        }
        .frame(height: 54)
        .accessibilityElement().accessibilityLabel(title).accessibilityValue("\(Int((value * 100).rounded())) %")
        .accessibilityAdjustableAction { change(min(1, max(0, value + ($0 == .increment ? 0.06 : -0.06)))) }
        .accessibilityAction(named: iconLabel ?? "") { iconAction?() }
    }

    private var content: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 17, weight: .medium)).frame(width: 26)
            Text(title).font(.system(size: 14, weight: .semibold))
            Spacer()
            Text("\(Int((value * 100).rounded())) %").font(.system(size: 14, weight: .semibold)).monospacedDigit()
        }
        .padding(.leading, 14).padding(.trailing, 20).frame(maxHeight: .infinity)
    }
}

struct SwitchRow: View {
    let symbol: String, title: String, detail: String
    let on: Bool
    let tint: Color
    let toggle: () -> Void
    let more: () -> Void
    @Local private var hover = false

    var body: some View {
        HStack(spacing: 0) {
            Button(action: more) {
                HStack(spacing: 12) {
                    Image(systemName: symbol).font(.system(size: 14, weight: .semibold))
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(on ? tint : .white.opacity(0.14)))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(.system(size: 14, weight: .semibold))
                        Text(detail).font(.system(size: 12)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                    }
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(hover ? 0.6 : 0))
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(Press()).onHover { hover = $0 }
            .accessibilityLabel("Réglages \(title), \(detail)")
            Button(action: toggle) {
                Capsule().fill(on ? tint : .white.opacity(0.2)).frame(width: 44, height: 26)
                    .overlay { Circle().fill(.white).padding(3).frame(width: 26).offset(x: on ? 9 : -9) }
            }
            .buttonStyle(Press()).accessibilityLabel(title).accessibilityValue(on ? "Activé" : "Désactivé")
        }
        .padding(.leading, 12).padding(.trailing, 16).padding(.vertical, 11)
        .animation(Motion.state, value: on)
    }
}

struct Quick: View {
    let symbol: String, title: String
    var help: String?
    var on = false
    var tint = Color.white
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 17, weight: .medium))
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(on ? tint : .white.opacity(0.16)))
                Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.85)).lineLimit(1).fixedSize()
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(Press())
        .animation(Motion.state, value: on)
        .help(help ?? title)
        .accessibilityLabel(help ?? title).accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct Footer: View {
    @ObservedObject var battery: Battery
    let controls: Controls
    let close: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: battery.plugged ? "bolt.fill" : "battery.75percent")
                .foregroundStyle(battery.plugged ? .green : battery.level <= 20 ? .red : .white.opacity(0.75))
            Text("\(battery.level) %").fontWeight(.semibold).monospacedDigit()
            Text(detail).foregroundStyle(.white.opacity(0.75))
            Spacer()
            Button { controls.settings("com.apple.systempreferences"); close() } label: {
                Image(systemName: "gearshape.fill").frame(width: 28, height: 28).foregroundStyle(.white.opacity(0.85))
            }
            .buttonStyle(Press()).accessibilityLabel("Réglages du Mac")
        }
        .font(.system(size: 12)).padding(.leading, 12).padding(.trailing, 6)
    }

    private var detail: String {
        guard let m = battery.minutes else { return battery.plugged ? "sur secteur" : "" }
        let t = m >= 60 ? "\(m / 60) h \(String(format: "%02d", m % 60))" : "\(m) min"
        return battery.charging ? "pleine dans \(t)" : "reste \(t)"
    }
}
