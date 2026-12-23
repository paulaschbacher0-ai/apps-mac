import SwiftUI
import UniformTypeIdentifiers

struct DockView: View {
    @ObservedObject var model: DockModel

    var body: some View {
        let scales = model.scales(), base = model.base, size = model.size
        HStack(alignment: .bottom, spacing: 0) {
            ForEach(Array(zip(model.cells, scales)), id: \.0.id) { cell, scale in
                switch cell {
                case .divider:
                    Capsule().fill(.white.opacity(0.22)).frame(width: 1, height: base * 0.7)
                        .frame(width: 17, height: base).contentShape(Rectangle())
                        .contextMenu { DockOptions(model: model) }
                case .app(let item):
                    AppIcon(model: model, item: item, side: base * scale).frame(width: (base + 6) * scale)
                        .transition(model.reduceMotion ? .opacity : .scale(scale: 0.95).combined(with: .opacity))
                case .trash:
                    TrashIcon(model: model, side: base * scale).frame(width: (base + 6) * scale)
                }
            }
        }
        .padding(.horizontal, 8).padding(.bottom, 12)
        .frame(width: size.width, height: size.height, alignment: .bottom)
        .background {
            Color.clear
                .glassEffect(.regular.tint(.black.opacity(0.6)), in: .rect(cornerRadius: 24))
                .contextMenu { DockOptions(model: model) }
        }
        .offset(y: model.shown || model.reduceMotion ? 0 : size.height + DockModel.margin + 30)
        .opacity(model.shown || !model.reduceMotion ? 1 : 0)
        .padding(.bottom, DockModel.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
    }
}

/// L'icône s'enfonce sous le clic.
private struct IconPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .brightness(configuration.isPressed ? -0.2 : 0)
            .scaleEffect(configuration.isPressed ? 0.97 : 1, anchor: .bottom)
            .animation(Motion.press, value: configuration.isPressed)
    }
}

private struct NameTag: ViewModifier {
    let name: String, visible: Bool
    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if visible {
                Text(name).font(.system(size: 13, weight: .medium)).foregroundStyle(.white).fixedSize()
                    .padding(.horizontal, 11).frame(height: 27)
                    .background(Capsule().fill(.black.opacity(0.85)))
                    .offset(y: -36)
                    .allowsHitTesting(false)
            }
        }
    }
}

private struct AppIcon: View {
    @ObservedObject var model: DockModel
    let item: DockItem
    let side: CGFloat
    @Local private var targeted = false

    var body: some View {
        let launching = model.launching.contains(item.id)
        Button { model.open(item) } label: {
            Group {
                if item.id == "/System/Applications/Calendar.app" { CalendarIcon(side: side) }
                else { Image(nsImage: item.icon).resizable().interpolation(.high) }
            }
                .frame(width: side, height: side)
                .overlay(alignment: .topTrailing) {
                    if let badge = model.badges[item.id] {
                        Text(badge).font(.system(size: side * 0.22, weight: .semibold)).monospacedDigit().foregroundStyle(.white)
                            .padding(.horizontal, side * 0.09).frame(minWidth: side * 0.36, minHeight: side * 0.36)
                            .background(Capsule().fill(.red))
                            .offset(x: side * 0.06, y: -side * 0.02)
                    }
                }
                .brightness(targeted ? -0.25 : 0)
                .modifier(Bounce(active: launching && !model.reduceMotion))
        }
        .buttonStyle(IconPress())
        .overlay(alignment: .bottom) {
            Circle().fill(.white.opacity(item.running ? 0.85 : 0)).frame(width: 4, height: 4).offset(y: 6)
        }
        .modifier(NameTag(name: item.name, visible: model.hovered == item.id && model.previewing != item.id))
        .onHover { if $0 { model.hovered = item.id } else if model.hovered == item.id { model.hovered = nil } }
        .onDrag {
            Dragging.path = item.id
            return NSItemProvider(object: item.id as NSString)
        }
        .onDrop(of: [.fileURL, .plainText], delegate: IconDrop(model: model, item: item, targeted: { targeted = $0 }))
        .contextMenu { menu }
        .accessibilityLabel(item.name)
        .accessibilityValue(item.running ? "Ouverte" : "")
    }

    @ViewBuilder private var menu: some View {
        Button("Ouvrir") { model.open(item) }
        Button("Afficher dans le Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
        Button(item.pinned ? "Retirer du Dock" : "Garder dans le Dock") { model.pin(item.id, !item.pinned) }
        if item.running {
            Divider()
            Button("Masquer") { model.apps(item).forEach { $0.hide() } }
            if !item.id.hasSuffix("/Finder.app") {
                Button("Quitter") { model.apps(item).forEach { $0.terminate() } }
            }
        }
    }
}

/// La date du jour, que seul le Dock d'Apple sait dessiner sur la vraie icône.
private struct CalendarIcon: View {
    let side: CGFloat
    var body: some View {
        TimelineView(.everyMinute) { ctx in
            VStack(spacing: -side * 0.04) {
                Text(ctx.date.formatted(.dateTime.weekday(.abbreviated).locale(Locale(identifier: "fr_FR"))).capitalized)
                    .font(.system(size: side * 0.17, weight: .semibold)).foregroundStyle(.red)
                Text(ctx.date.formatted(.dateTime.day())).font(.system(size: side * 0.42)).foregroundStyle(.white)
            }
            .frame(width: side * 0.82, height: side * 0.82)
            .background(RoundedRectangle(cornerRadius: side * 0.2, style: .continuous).fill(Color(white: 0.11)))
            .frame(width: side, height: side)
        }
    }
}

private struct Bounce: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        content.offset(y: active ? -16 : 0)
            .animation(active ? .easeOut(duration: 0.32).repeatForever(autoreverses: true) : Motion.enter, value: active)
    }
}

/// Icône du Dock en cours de déplacement.
private enum Dragging { static var path: String? }

private struct IconDrop: DropDelegate {
    let model: DockModel, item: DockItem
    let targeted: (Bool) -> Void

    private func isFile(_ info: DropInfo) -> Bool { info.hasItemsConforming(to: [.fileURL]) }
    func validateDrop(info: DropInfo) -> Bool { isFile(info) || Dragging.path != nil }
    func dropEntered(info: DropInfo) {
        if isFile(info) { targeted(true) } else if let p = Dragging.path { model.move(p, onto: item.id) }
    }
    func dropExited(info: DropInfo) { targeted(false) }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: isFile(info) ? .copy : .move) }
    func performDrop(info: DropInfo) -> Bool {
        targeted(false)
        guard isFile(info) else { Dragging.path = nil; model.savePins(); return true }
        load(info) { model.drop($0, on: item) }
        return true
    }
}

private func load(_ info: DropInfo, _ done: @escaping ([URL]) -> Void) {
    let group = DispatchGroup()
    var urls: [URL] = []
    for p in info.itemProviders(for: [.fileURL]) {
        group.enter()
        _ = p.loadObject(ofClass: URL.self) { url, _ in
            DispatchQueue.main.async { if let url { urls.append(url) }; group.leave() }
        }
    }
    group.notify(queue: .main) { if !urls.isEmpty { done(urls) } }
}

private struct TrashDrop: DropDelegate {
    let targeted: (Bool) -> Void
    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.fileURL]) }
    func dropEntered(info: DropInfo) { targeted(true) }
    func dropExited(info: DropInfo) { targeted(false) }
    func performDrop(info: DropInfo) -> Bool {
        targeted(false)
        // Mise à la corbeille classique : tout reste récupérable.
        load(info) { NSWorkspace.shared.recycle($0) { _, error in if error != nil { DispatchQueue.main.async { NSSound.beep() } } } }
        return true
    }
}

private struct TrashIcon: View {
    @ObservedObject var model: DockModel
    let side: CGFloat
    @Local private var targeted = false
    private static let empty = NSImage(named: NSImage.trashEmptyName) ?? NSImage()
    private static let full = NSImage(named: NSImage.trashFullName) ?? NSImage()

    var body: some View {
        Button { NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")) } label: {
            Image(nsImage: model.trashFull ? Self.full : Self.empty).resizable().interpolation(.high).frame(width: side, height: side).brightness(targeted ? -0.25 : 0)
        }
        .buttonStyle(IconPress())
        .modifier(NameTag(name: "Corbeille", visible: model.hovered == "trash"))
        .onHover { if $0 { model.hovered = "trash" } else if model.hovered == "trash" { model.hovered = nil } }
        .onDrop(of: [.fileURL], delegate: TrashDrop { targeted = $0 })
        .accessibilityLabel("Corbeille")
    }
}
