import AppKit
import ApplicationServices
import ServiceManagement
import SwiftUI

struct DockOptions: View {
    @ObservedObject var model: DockModel
    @AppStorage(Previews.key) private var previews = true
    var body: some View {
        Toggle("Toujours visible", isOn: Binding(get: { model.alwaysShown }, set: { model.alwaysShown = $0 }))
        Toggle("Aperçu des fenêtres au survol", isOn: $previews)
        if !AXIsProcessTrusted() {
            Button("Afficher les pastilles de notifications…") {
                _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
            }
        }
        Toggle("Lancer à l’ouverture de session", isOn: Binding(get: { SMAppService.mainApp.status == .enabled }, set: { on in
            do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
            catch { NSAlert(error: error).runModal() }
        }))
        Divider()
        Button("Quitter et remettre le Dock d’Apple") { NSApp.terminate(nil) }
    }
}

final class DockPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override func constrainFrameRect(_ r: NSRect, to s: NSScreen?) -> NSRect { r }
}
final class DockHost<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
}

@main
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = DockModel()
    private var panel: DockPanel!
    private var link: CADisplayLink?
    private var monitors: [Any] = []
    private var inside = false
    private var edgeSince: Date?
    private var leftAt = Date.distantPast
    private var term: DispatchSourceSignal?
    /// `--essai` : s'affiche au-dessus du Dock d'Apple sans le masquer.
    private let trial = CommandLine.arguments.contains("--essai")
    private var lift: CGFloat = 0
    private lazy var previews = Previews(model)
    private var onPreview = false

    static func main() {
        let app = NSApplication.shared, d = AppDelegate()
        app.delegate = d
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(d) { app.run() }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        signal(SIGTERM, SIG_IGN)
        let t = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        t.setEventHandler { NSApp.terminate(nil) }
        t.resume()
        term = t

        model.start()
        if trial { lift = (NSScreen.screens.first.map { $0.visibleFrame.minY - $0.frame.minY } ?? 0) }
        panel = DockPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.level = .init(rawValue: Int(CGWindowLevelForKey(.dockWindow)))
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        let host = DockHost(rootView: DockView(model: model))
        host.safeAreaRegions = []
        host.sizingOptions = []
        panel.contentView = host
        place()
        panel.orderFrontRegardless()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.place() }

        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseUp]
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: moves) { [weak self] _ in self?.track() } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: moves) { [weak self] e in self?.track(); return e } as Any)
        Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.track(); self?.updateVisibility() }.tolerance = 0.05

        previews.bottom = { [weak self] in
            guard let self else { return 0 }
            // Juste au-dessus de l'icône agrandie.
            return self.screen.minY + self.lift + DockModel.margin + 12 + self.model.base * (self.model.reduceMotion ? 1 : 1.5) + 10
        }
        model.onOpen = { [weak self] in self?.previews.dismiss() }
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDragged]) { [weak self] e in
            if e.window === self?.panel { self?.previews.dismiss() }
            return e
        } as Any)

        link = host.displayLink(target: self, selector: #selector(frame(_:)))
        link?.isPaused = true
        link?.add(to: .main, forMode: .common)
        if !trial { AppleDock.hide() }
    }

    func applicationWillTerminate(_ n: Notification) { if !trial { AppleDock.restore() } }

    private var screen: NSRect { NSScreen.screens.first?.frame ?? .zero }

    private func place() {
        model.width = screen.width
        panel.setFrame(NSRect(x: screen.minX, y: screen.minY + lift, width: screen.width, height: DockModel.panelHeight), display: true)
    }

    @objc private func frame(_ l: CADisplayLink) { if !model.tick(l.timestamp) { l.isPaused = true } }

    /// Zone occupée, icônes agrandies comprises.
    private var zone: NSRect {
        let s = model.size, extra: CGFloat = inside ? model.base * 0.5 : 0
        return NSRect(x: screen.midX - s.width / 2, y: screen.minY + lift - 2, width: s.width, height: s.height + DockModel.margin + extra + 2)
    }

    private func track() {
        let p = NSEvent.mouseLocation, now = model.shown && zone.contains(p)
        if inside && !now { leftAt = Date() }
        inside = now
        panel.ignoresMouseEvents = !now
        model.point(now ? p.x - screen.midX : nil)
        link?.isPaused = false
        onPreview = previews.update(p)

        // Pousser le curseur contre le bord bas ramène le Dock.
        let atEdge = p.y <= screen.minY + lift + 2 && abs(p.x - screen.midX) < model.size.width / 2 + 40
        if atEdge { edgeSince = edgeSince ?? Date() } else { edgeSince = nil }
        if !model.shown, let since = edgeSince, Date().timeIntervalSince(since) > 0.08 { leftAt = Date(); model.show(true) }
    }

    /// Le Dock s'efface dès qu'une fenêtre passe dessous.
    private func updateVisibility() {
        if model.alwaysShown || inside || onPreview || previews.shown || edgeSince != nil { model.show(true); return }
        guard Date().timeIntervalSince(leftAt) > 0.35, RunLoop.main.currentMode != .eventTracking else { return }
        model.show(!covered())
    }

    private func covered() -> Bool {
        let s = model.size
        // Repère des fenêtres : origine en haut à gauche de l'écran principal.
        let area = CGRect(x: screen.midX - s.width / 2, y: screen.height - lift - s.height - DockModel.margin, width: s.width, height: s.height)
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains { w in
            guard w[kCGWindowLayer as String] as? Int == 0, (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let b = w[kCGWindowBounds as String], let r = CGRect(dictionaryRepresentation: b as! CFDictionary) else { return false }
            return r.width > 60 && r.height > 60 && r.intersects(area)
        }
    }
}
