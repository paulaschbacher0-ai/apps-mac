import AppKit
import SwiftUI

final class IslandPanel: NSPanel {
    /// Le clavier n'est accepté que devant le champ de texte.
    var acceptsKeyboard: () -> Bool = { false }
    override var canBecomeKey: Bool { acceptsKeyboard() }
    var onEscape: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { onEscape?() }
    override var canBecomeMain: Bool { false }
    // Sans cela, macOS repousse la fenêtre sous la barre des menus.
    override func constrainFrameRect(_ r: NSRect, to screen: NSScreen?) -> NSRect { r }
}

final class ClickThroughHost<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@main
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = IslandModel()
    private var panel: IslandPanel!
    private var monitors: [Any] = []
    private var watch: Timer?
    private var swipe: CGFloat = 0
    private var velocity: CGFloat = 0
    private var lastScroll: TimeInterval = 0
    private var swiping = false
    private var pressedInside: Bool?
    private var dragBoard = NSPasteboard(name: .drag).changeCount

    static func main() {
        let app = NSApplication.shared, delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        panel = IslandPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        // Seul le champ de texte prend le clavier, pas les autres boutons.
        panel.becomesKeyOnlyIfNeeded = true
        panel.onEscape = { [weak self] in self?.model.close() }
        panel.acceptsKeyboard = { [weak self] in self?.model.expanded == true && self?.model.page == .claude }
        keyboard()
        panel.level = .init(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        let host = ClickThroughHost(rootView: IslandView(model: model))
        host.safeAreaRegions = []
        host.sizingOptions = []
        panel.contentView = host
        place()
        panel.orderFrontRegardless()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.place() }

        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseUp]
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: moves) { [weak self] _ in self?.track() } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: moves) { [weak self] e in self?.track(); return e } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in self?.scroll(e) == true ? nil : e } as Any)
        signal(SIGPIPE, SIG_IGN)
        #if DEBUG
        // Ce test se passe du son, du Bluetooth et donc de toute autorisation.
        if CommandLine.arguments.contains("--voix") || CommandLine.arguments.contains("--ecrit") || CommandLine.arguments.contains("--effet") { model.startVoice(); return Snapshot.runIfAsked(model) }
        #endif
        model.start()
        #if DEBUG
        Snapshot.runIfAsked(model)
        #endif
    }

    func applicationWillTerminate(_ n: Notification) { model.mixer.stop(); model.music.stop(); model.voice.quit() }

    private func keyboard() {
        model.voice.onFocus = { [weak self] in self?.panel.makeKeyAndOrderFront(nil) }
        // Retirer puis remettre la fenêtre rend le clavier à l'app qu'on utilisait.
        model.releaseKeyboard = { [weak self] in
            guard let self else { return }
            self.model.typing = false
            self.panel.makeFirstResponder(nil)
            self.panel.orderOut(nil); self.panel.orderFrontRegardless()
            if NSApp.isActive { NSApp.deactivate() }
        }
        let c = NotificationCenter.default
        c.addObserver(forName: NSWindow.didBecomeKeyNotification, object: panel, queue: .main) { [weak self] _ in self?.model.typing = true }
        c.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            self?.model.typing = false
            self?.track()
        }
        // Sans ce menu (invisible), copier, coller et annuler ne marcheraient pas dans le champ.
        let edit = NSMenu(title: "Édition")
        edit.addItem(withTitle: "Annuler", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Couper", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copier", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Coller", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Tout sélectionner", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let item = NSMenuItem(), menu = NSMenu()
        item.submenu = edit
        menu.addItem(item)
        NSApp.mainMenu = menu
    }

    private func place() {
        // L'écran à encoche en priorité, sinon l'écran principal avec une île dessinée.
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main else { return }
        if let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea, screen.safeAreaInsets.top > 0 {
            model.notch = CGSize(width: r.minX - l.maxX, height: screen.safeAreaInsets.top)
        } else {
            model.notch = CGSize(width: 180, height: max(24, screen.frame.maxY - screen.visibleFrame.maxY))
        }
        let s = IslandModel.panelSize
        panel.setFrame(NSRect(x: screen.frame.midX - s.width / 2, y: screen.frame.maxY - s.height, width: s.width, height: s.height), display: true)
    }

    func track(at p: NSPoint = NSEvent.mouseLocation) {
        let s = model.size, pad: CGFloat = model.expanded ? 8 : 0
        let rect = NSRect(x: panel.frame.midX - s.width / 2 - pad, y: panel.frame.maxY - s.height - pad,
                          width: s.width + 2 * pad, height: s.height + pad + 4)
        let inside = rect.contains(p), pressed = NSEvent.pressedMouseButtons != 0
        // Bouton enfoncé : ne pas ouvrir au passage, ne pas fermer pendant un réglage.
        // Exception : un fichier qu'on apporte ouvre l'étagère.
        if pressed {
            // Un geste commencé dans l'île (réglage, fichier qu'on en sort) la garde ouverte.
            if pressedInside == nil { pressedInside = inside && model.expanded }
            if pressedInside == true { return }
            let board = NSPasteboard(name: .drag)
            guard board.changeCount != dragBoard, board.types?.contains(.fileURL) == true else { return }
            if inside {
                panel.ignoresMouseEvents = false
                if !model.expanded { model.open(.shelf) }
            }
            model.hover(inside)
            return
        }
        dragBoard = NSPasteboard(name: .drag).changeCount
        pressedInside = nil
        // Un menu ouvert garde l'île en place.
        if !inside, model.expanded, RunLoop.main.currentMode == .eventTracking { return }
        panel.ignoresMouseEvents = !inside
        model.hover(inside)
        if inside, watch == nil {
            // Filet de sécurité si macOS ne signale pas la sortie du curseur.
            watch = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in self?.track() }
        } else if !inside, !model.expanded, !model.hovering {
            watch?.invalidate(); watch = nil
        }
    }

    /// Balayage horizontal au trackpad : la page suit les doigts.
    private func scroll(_ e: NSEvent) -> Bool {
        guard model.expanded else { return false }
        if e.momentumPhase != [] { return !swiping && abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) }
        if e.phase == .began { swipe = 0; velocity = 0; swiping = false; lastScroll = e.timestamp }
        if e.phase == .ended || e.phase == .cancelled {
            guard swiping else { return false }
            swiping = false
            model.endSwipe(velocity: e.timestamp - lastScroll > 0.08 ? 0 : velocity)
            return true
        }
        guard e.phase != [] else { return false }
        if !swiping, abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) * 1.2 { swiping = true }
        guard swiping else { return false }
        swipe += e.scrollingDeltaX
        let ms = max(1, (e.timestamp - lastScroll) * 1000)
        velocity = velocity * 0.6 + (e.scrollingDeltaX / ms) * 0.4
        lastScroll = e.timestamp
        model.swipe(swipe)
        return true
    }
}
