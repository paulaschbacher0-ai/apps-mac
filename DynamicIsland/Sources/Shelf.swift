import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Garde des fichiers sous la main. Ce sont des raccourcis : les originaux ne bougent jamais.
final class Shelf: ObservableObject {
    @Published private(set) var files: [URL] = []

    func add(_ urls: [URL]) {
        withAnimation(Motion.page) { files.append(contentsOf: urls.filter { $0.isFileURL && !files.contains($0) }) }
    }
    func remove(_ url: URL) { withAnimation(Motion.close) { files.removeAll { $0 == url } } }
    func clear() { withAnimation(Motion.close) { files.removeAll() } }

    func airDrop() {
        let existing = files.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty, let s = NSSharingService(named: .sendViaAirDrop), s.canPerform(withItems: existing) else { NSSound.beep(); return }
        NSApp.activate()
        s.perform(withItems: existing)
    }

    func accept(_ providers: [NSItemProvider]) -> Bool {
        let usable = providers.filter { $0.canLoadObject(ofClass: URL.self) }
        for p in usable {
            _ = p.loadObject(ofClass: URL.self) { [weak self] url, _ in
                if let url { DispatchQueue.main.async { self?.add([url]) } }
            }
        }
        return !usable.isEmpty
    }
}

struct ShelfPage: View {
    @ObservedObject var shelf: Shelf

    var body: some View {
        if shelf.files.isEmpty {
            Empty(symbol: "tray.and.arrow.down", title: "Étagère vide", text: "Glisse des fichiers sur l’encoche pour les garder sous la main.")
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) { ForEach(shelf.files, id: \.self) { item($0) } }
                }
                .frame(maxHeight: .infinity)
                HStack(spacing: 8) {
                    Pill("AirDrop", tint: .cyan) { shelf.airDrop() }
                    Pill("Vider") { shelf.clear() }
                    Spacer()
                    Text(shelf.files.count == 1 ? "1 fichier" : "\(shelf.files.count) fichiers")
                        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
                }
            }
        }
    }

    private func item(_ url: URL) -> some View {
        VStack(spacing: 6) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 52, height: 52)
            Text(url.lastPathComponent).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
        }
        .frame(width: 88, height: 96)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.white.opacity(0.08)))
        .overlay(alignment: .topTrailing) {
            Button { shelf.remove(url) } label: {
                Image(systemName: "xmark.circle.fill").font(.system(size: 14)).foregroundStyle(.white.opacity(0.6)).frame(width: 24, height: 24)
            }
            .buttonStyle(PressStyle()).accessibilityLabel("Retirer \(url.lastPathComponent)")
        }
        .onTapGesture(count: 2) { NSWorkspace.shared.open(url) }
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        .help("Double-clic pour ouvrir, ou glisse-le ailleurs")
    }
}
