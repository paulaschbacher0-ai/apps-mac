import AppKit
import SwiftUI

/// Aperçu des fenêtres d'une app, au-dessus de son icône.
final class Previews: ObservableObject {
    static let thumb: CGFloat = 128, gap: CGFloat = 8, pad: CGFloat = 12, shadow: CGFloat = 24
    static let key = "apercus"
    static var enabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    @Published private(set) var item: DockItem?
    @Published private(set) var windows: [AppWindow] = []
    @Published private(set) var shown = false
    @Published private(set) var blocked = false
    @Published private(set) var anchor: CGFloat = 0.5

    private let model: DockModel
    private let panel = DockPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private var pending: (id: String, work: DispatchWorkItem)?
    private var leaving: DispatchWorkItem?
    private var hiding: DispatchWorkItem?
    private var load: Task<Void, Never>?
    /// Après un clic, l'aperçu ne revient que si le curseur quitte l'icône.
    private var muted: String?
    private var memory: [CGWindowID: NSImage] = [:]
    var bottom: () -> CGFloat = { 0 }

    init(_ model: DockModel) {
        self.model = model
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.level = .init(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        let host = DockHost(rootView: PreviewView(previews: self))
        host.safeAreaRegions = []
        host.sizingOptions = []
        panel.contentView = host
    }

    // MARK: - Suivi du curseur

    /// Appelé à chaque mouvement. Vrai si le curseur est sur l'aperçu.
    @discardableResult
    func update(_ p: NSPoint) -> Bool {
        if shown, panel.frame.insetBy(dx: Self.shadow, dy: Self.shadow - 8).contains(p) {
            pending?.work.cancel(); pending = nil
            leaving?.cancel(); leaving = nil
            return true
        }
        let id = model.hovered
        if id != muted { muted = nil }
        guard Self.enabled, let id, id != muted, model.running.contains(id) else {
            pending?.work.cancel(); pending = nil
            if shown, leaving == nil {
                let w = DispatchWorkItem { [weak self] in self?.hide() }
                leaving = w
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: w)
            }
            return false
        }
        leaving?.cancel(); leaving = nil
        if (shown && item?.id == id) || pending?.id == id { return false }
        pending?.work.cancel()
        let w = DispatchWorkItem { [weak self] in self?.pending = nil; self?.open(id) }
        pending = (id, w)
        // Un temps d'arrêt avant le premier ; ensuite on passe d'une app à l'autre presque sans attendre.
        DispatchQueue.main.asyncAfter(deadline: .now() + (shown ? 0.09 : 0.28), execute: w)
        return false
    }

    func dismiss() {
        muted = model.hovered
        pending?.work.cancel(); pending = nil
        hide()
    }

    private func hide() {
        load?.cancel()
        leaving?.cancel(); leaving = nil
        guard shown else { return }
        model.previewing = nil
        withAnimation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.12)) { shown = false }
        let h = DispatchWorkItem { [weak self] in
            self?.panel.orderOut(nil)
            self?.item = nil; self?.windows = []
        }
        hiding = h
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: h)
    }

    // MARK: - Contenu

    private func open(_ id: String) {
        guard let next = model.cells.lazy.compactMap({ if case .app(let i) = $0, i.id == id { i } else { nil } }).first else { return }
        load?.cancel()
        guard Windows.allowed else { return present(next, [], blocked: true) }
        let pids = Set(model.apps(next).map(\.processIdentifier))
        load = Task { @MainActor [weak self] in
            let list = await Windows.list(pids)
            guard let self, !Task.isCancelled, self.model.hovered == id else { return }
            if list.isEmpty { self.hide(); return }
            self.memory = self.memory.filter { m in list.contains { $0.windowID == m.key } || self.windows.contains { $0.id == m.key } }
            self.present(next, list.map {
                AppWindow(id: $0.windowID, pid: $0.owningApplication?.processID ?? 0, title: $0.title ?? "", size: $0.frame.size, image: self.memory[$0.windowID])
            }, blocked: false)
            await withTaskGroup(of: (CGWindowID, NSImage?).self) { group in
                for w in list { group.addTask { (w.windowID, await Windows.capture(w, height: Self.thumb)) } }
                for await (wid, image) in group {
                    guard !Task.isCancelled, let image, let i = self.windows.firstIndex(where: { $0.id == wid }) else { continue }
                    self.memory[wid] = image
                    self.windows[i].image = image
                }
            }
        }
    }

    private func present(_ next: DockItem, _ list: [AppWindow], blocked b: Bool) {
        hiding?.cancel()
        item = next; windows = list; blocked = b
        model.previewing = next.id
        place()
        panel.orderFrontRegardless()
        guard !shown else { return } // déjà ouvert : on change d'app sans animation
        withAnimation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.18)) { shown = true }
    }

    static func width(_ w: AppWindow) -> CGFloat { min(230, max(110, thumb * w.size.width / max(1, w.size.height))) }

    private func place() {
        guard let screen = NSScreen.screens.first?.frame, let item else { return }
        let cards = windows.reduce(-Self.gap) { $0 + Self.width($1) + Self.gap }
        let w = min(screen.width - 40, (blocked ? 270 : cards) + Self.pad * 2), h = (blocked ? 92 : 28 + Self.thumb + 24) + Self.pad * 2
        let centre = screen.midX + model.centre(item.id)
        let x = min(max(centre - w / 2, screen.minX + 8), screen.maxX - w - 8)
        anchor = (centre - x) / w
        panel.setFrame(NSRect(x: x - Self.shadow, y: bottom() - Self.shadow, width: w + Self.shadow * 2, height: h + Self.shadow * 2), display: true)
    }

    // MARK: - Actions

    func pick(_ w: AppWindow) {
        let app = item
        dismiss()
        DispatchQueue.global(qos: .userInitiated).async { [model] in
            let ok = Windows.focus(w)
            DispatchQueue.main.async {
                if !ok, let app { model.open(app) }
                if !AXIsProcessTrusted() { Self.askAccessibility() }
            }
        }
    }

    func close(_ w: AppWindow) {
        guard AXIsProcessTrusted() else { return Self.askAccessibility() }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard Windows.close(w) else { return }
            Thread.sleep(forTimeInterval: 0.35)
            // Toujours là : l'app demande sans doute d'enregistrer.
            let still = (CGWindowListCopyWindowInfo([.optionIncludingWindow], w.id) as? [[String: Any]])?.first?[kCGWindowIsOnscreen as String] as? Bool ?? false
            DispatchQueue.main.async {
                guard let self, self.shown else { return }
                if still { self.pick(w); return }
                self.windows.removeAll { $0.id == w.id }
                if self.windows.isEmpty { self.hide() } else { self.place() }
            }
        }
    }

    func allow() { dismiss(); CGRequestScreenCaptureAccess() }
    static func askAccessibility() { _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary) }
}

private struct PreviewPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.97 : 1).animation(Motion.press, value: configuration.isPressed)
    }
}

struct PreviewView: View {
    @ObservedObject var previews: Previews
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let item = previews.item {
                HStack(spacing: 7) {
                    Image(nsImage: item.icon).resizable().frame(width: 18, height: 18)
                    Text(item.name).font(.system(size: 13, weight: .semibold))
                }
                .padding(.leading, 4).frame(height: 20).padding(.bottom, 8)
                if previews.blocked {
                    Text("macOS demande ton accord pour montrer les fenêtres.").font(.system(size: 12)).foregroundStyle(.white.opacity(0.75)).lineLimit(1).fixedSize()
                        .minimumScaleFactor(0.8).padding(.leading, 4)
                    Spacer(minLength: 0)
                    Button { previews.allow() } label: {
                        Text("Autoriser les aperçus").font(.system(size: 13, weight: .semibold)).foregroundStyle(.black)
                            .frame(maxWidth: .infinity).frame(height: 32).background(Capsule().fill(.white))
                    }
                    .buttonStyle(PreviewPress())
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: Previews.gap) {
                            ForEach(previews.windows) { WindowCard(previews: previews, window: $0, icon: item.icon) }
                        }
                    }
                }
            }
        }
        .padding(Previews.pad)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { Color.clear.glassEffect(.regular.tint(.black.opacity(0.45)), in: .rect(cornerRadius: 26)) }
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .foregroundStyle(.white)
        .scaleEffect(previews.shown || reduce ? 1 : 0.96, anchor: UnitPoint(x: previews.anchor, y: 1))
        .opacity(previews.shown ? 1 : 0)
        .padding(Previews.shadow)
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
    }
}

private struct WindowCard: View {
    let previews: Previews
    let window: AppWindow
    let icon: NSImage
    @Local private var hover = false

    var body: some View {
        let w = Previews.width(window), name = window.title.isEmpty ? "Sans titre" : window.title
        Button { previews.pick(window) } label: {
            VStack(spacing: 6) {
                ZStack {
                    Color.white.opacity(0.08)
                    if let i = window.image { Image(nsImage: i).resizable().interpolation(.high).aspectRatio(contentMode: .fit) }
                    else { Image(nsImage: icon).resizable().frame(width: 48, height: 48).opacity(0.8) }
                }
                .frame(width: w, height: Previews.thumb)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(hover ? 0.9 : 0.12), lineWidth: hover ? 2 : 1) }
                Text(name).font(.system(size: 11)).lineLimit(1).truncationMode(.middle).foregroundStyle(.white.opacity(hover ? 1 : 0.75))
                    .frame(width: w - 8, height: 14)
            }
        }
        .buttonStyle(PreviewPress())
        .overlay(alignment: .topLeading) {
            if hover {
                Button { previews.close(window) } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 22, height: 22).background(Circle().fill(.black.opacity(0.75)))
                }
                .buttonStyle(PreviewPress()).padding(7).accessibilityLabel("Fermer \(name)")
            }
        }
        .onHover { hover = $0 }
        .accessibilityLabel(name)
    }
}
