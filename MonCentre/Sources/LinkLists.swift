import SwiftUI

/// Une ligne, en pilule, à l'intérieur d'une carte.
private struct LinkRow<Trailing: View>: View {
    let symbol: String
    var strength = 1.0
    let title: String
    var detail: String?
    var on = false, busy = false
    let label: String
    let action: () -> Void
    @ViewBuilder let trailing: Trailing
    @Local private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol, variableValue: strength).font(.system(size: 13, weight: .medium)).frame(width: 24)
                    .foregroundStyle(on ? .blue : .white)
                Text(title).font(.system(size: 13, weight: on ? .semibold : .regular)).lineLimit(1)
                Spacer(minLength: 6)
                if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(.white.opacity(0.7)).lineLimit(1).fixedSize() }
                if busy { ProgressView().controlSize(.small).frame(width: 16) } else { trailing.font(.system(size: 11, weight: .semibold)) }
            }
            .padding(.horizontal, 12).frame(height: LinkList<EmptyView>.row)
            .background(Capsule().fill(.white.opacity(hover ? 0.12 : 0)))
        }
        .buttonStyle(Press()).onHover { hover = $0 }
        .accessibilityLabel(label)
    }
}

/// Montre quatre lignes et demie : la moitié visible indique qu'on peut faire défiler.
struct LinkList<Content: View>: View {
    static var row: CGFloat { 36 }
    let count: Int
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView(.vertical, showsIndicators: false) { VStack(spacing: 0) { content }.padding(.bottom, 6) }
            .frame(height: count > 4 ? Self.row * 4.5 : Self.row * CGFloat(max(count, 1)) + 6)
            // Le bas s'estompe au lieu d'être coupé net.
            .mask { VStack(spacing: 0) { Color.black; LinearGradient(colors: [.black, count > 4 ? .clear : .black], startPoint: .top, endPoint: .bottom).frame(height: 22) } }
            .padding(.horizontal, 8)
    }
}

private struct Note: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.white.opacity(0.7))
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).frame(height: LinkList<EmptyView>.row)
    }
}

struct WifiList: View {
    @ObservedObject var links: Links
    let settings: () -> Void
    let privacy: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let name = links.asking { PasswordRow(name: name, busy: links.joining == name, send: links.submit).id(name) }
            if let p = links.problem { Note(text: p).foregroundStyle(.orange) }
            if links.needsLocation {
                LinkRow(symbol: "location.fill", title: "Autoriser les noms des réseaux", label: "Autoriser la localisation pour voir les noms des réseaux", action: privacy) { Image(systemName: "chevron.right") }
                    .padding(.horizontal, 8)
            }
            LinkList(count: links.networks.count) {
                if links.networks.isEmpty { Note(text: links.scanning ? "Recherche des réseaux…" : "Aucun réseau trouvé") }
                ForEach(links.networks) { n in
                    LinkRow(symbol: "wifi", strength: n.strength, title: n.name, detail: n.current ? nil : n.known ? "Enregistré" : nil,
                            on: n.current, busy: links.joining == n.name,
                            label: "\(n.name)\(n.current ? ", connecté" : n.known ? ", enregistré" : "")\(n.open ? ", sans mot de passe" : "")") {
                        if links.choose(n) { settings() }
                    } trailing: {
                        if n.current { Image(systemName: "checkmark").foregroundStyle(.blue) }
                        else if !n.open { Image(systemName: "lock.fill").foregroundStyle(.white.opacity(0.55)) }
                    }
                }
            }
        }
    }
}

private struct PasswordRow: View {
    let name: String
    let busy: Bool
    let send: (String) -> Void
    @Local private var password = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            SecureField("", text: Binding(get: { password }, set: { password = $0 }), prompt: Text("Mot de passe de \(name)").foregroundStyle(.white.opacity(0.6)))
                .textFieldStyle(.plain).font(.system(size: 13)).focused($focused).disabled(busy)
                .onSubmit { send(password) }
            Button { send(password) } label: {
                Group { if busy { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.right").font(.system(size: 12, weight: .bold)) } }
                    .frame(width: 28, height: 28).background(Circle().fill(password.isEmpty ? .white.opacity(0.16) : .blue))
            }
            .buttonStyle(Press()).disabled(password.isEmpty || busy).accessibilityLabel("Se connecter à \(name)")
        }
        .padding(.leading, 16).padding(.trailing, 5).frame(height: 38)
        .background(Capsule().fill(.black.opacity(0.3)))
        .padding(.horizontal, 12).padding(.bottom, 6)
        .onAppear { focused = true }
    }
}

struct DeviceList: View {
    @ObservedObject var links: Links
    let settings: () -> Void

    var body: some View {
        // Une ligne de plus que d'appareils : le jumelage.
        LinkList(count: links.devices.count + 1) {
            if !links.devicesRead { Note(text: "Lecture des appareils…") }
            ForEach(links.devices) { d in
                LinkRow(symbol: d.symbol, title: d.name, detail: links.failed == d.id ? "Ne répond pas" : d.battery,
                        on: d.connected, busy: links.linking.contains(d.id),
                        label: "\(d.name), \(d.connected ? "connecté, déconnecter" : "connecter")") { links.toggle(d) } trailing: {
                    if d.connected { Image(systemName: "checkmark").foregroundStyle(.blue) }
                }
            }
            LinkRow(symbol: "plus", title: "Jumeler un appareil", label: "Jumeler un nouvel appareil dans les Réglages", action: settings) { Image(systemName: "chevron.right").foregroundStyle(.white.opacity(0.55)) }
        }
    }
}
