import AppKit
import Carbon.HIToolbox
import Combine
import ServiceManagement
import SwiftUI

final class CentrePanel: NSPanel {
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ s: Any?) { onEscape?() }
}
final class CentreHost<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
}

@main
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let controls = Controls(), links = Links(), state = PanelState()
    private var item: NSStatusItem!
    private var panel: CentrePanel!
    private var host: NSView!
    private var monitor: Any?
    private var hiding: DispatchWorkItem?
    private var hotKey: EventHotKeyRef?
    private var resize: AnyCancellable?
    private let takeover = Takeover()
    private static let replaceKey = "remplacerApple"
    private var replaces: Bool { UserDefaults.standard.object(forKey: Self.replaceKey) as? Bool ?? true }
    /// L'icône sous laquelle le panneau s'ouvre : celle d'Apple si on l'a remplacée, sinon la nôtre.
    private var trigger: NSRect? { takeover.frame ?? item.button?.window?.frame }

    static func main() {
        let app = NSApplication.shared, d = AppDelegate()
        app.delegate = d
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(d) { app.run() }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        controls.start()
        controls.refresh()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = "MonCentre"
        item.button?.image = NSImage(systemSymbolName: "slider.horizontal.2.square", accessibilityDescription: "Mon Centre")
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])

        panel = CentrePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.onEscape = { [weak self] in self?.close(animated: false) }
        let h = CentreHost(rootView: CentreView(state: state, controls: controls, links: links, close: { [weak self] in self?.close(animated: true) },
                                              closeNow: { [weak self] in self?.close(animated: false) }))
        h.safeAreaRegions = []
        panel.contentView = h
        host = h
        editMenu()
        registerHotKey()
        takeover.onClick = { [weak self] in self?.toggle() }
        takeover.onMenu = { [weak self] in self?.showMenu() }
        // Une seule icône à la fois ; la nôtre revient si l'accord d'accessibilité manque.
        takeover.onChange = { [weak self] on in self?.close(animated: false); self?.item.isVisible = !on }
        if replaces { takeover.start() }
        // Le panneau suit la taille de son contenu (sorties audio qui apparaissent, etc.).
        resize = controls.objectWillChange.merge(with: links.objectWillChange).receive(on: DispatchQueue.main).sink { [weak self] in
            guard let self, self.state.open, abs(self.host.fittingSize.height - self.panel.frame.height) > 1 else { return }
            self.place()
        }
    }

    /// Menu invisible : sans lui, ⌘V ne marche pas dans le champ du mot de passe.
    private func editMenu() {
        let main = NSMenu(), item = NSMenuItem(), edit = NSMenu(title: "Édition")
        edit.addItem(withTitle: "Couper", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copier", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Coller", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Tout sélectionner", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        item.submenu = edit
        main.addItem(item)
        NSApp.mainMenu = main
    }

    @objc private func clicked() {
        if NSApp.currentEvent?.type == .rightMouseDown { return showMenu() }
        toggle()
    }

    private func toggle() { state.open ? close(animated: true) : open(animated: true) }

    private func open(animated: Bool) {
        hiding?.cancel()
        controls.panelOpened()
        links.opened()
        place()
        panel.makeKeyAndOrderFront(nil)
        item.button?.highlight(true)
        // Au clavier, rien ne s'anime : c'est un geste répété, il doit être instantané.
        if animated { withAnimation(Motion.enter) { state.open = true } } else { state.open = true }
        monitor = monitor ?? NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            // Un clic sur l'icône est déjà géré par le bouton : le fermer ici le ferait rouvrir aussitôt.
            guard let self, self.trigger?.contains(NSEvent.mouseLocation) != true else { return }
            self.close(animated: true)
        }
    }

    private func place() {
        guard let frame = trigger, let screen = NSScreen.screens.first(where: { $0.frame.intersects(frame) }) ?? NSScreen.main else { return }
        let size = host.fittingSize, margin: CGFloat = 20
        // Aligné sous l'icône, sans dépasser de l'écran.
        let x = min(max(frame.midX - size.width / 2, screen.frame.minX - margin + 8), screen.frame.maxX - size.width + margin - 8)
        panel.setFrame(NSRect(x: x, y: frame.minY - size.height + margin - 6, width: size.width, height: size.height), display: true)
        state.anchor = (frame.midX - x - margin) / CentreView.width
    }

    private func close(animated: Bool) {
        guard state.open else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        controls.panelClosed()
        links.closed()
        item.button?.highlight(false)
        guard animated else { state.open = false; panel.orderOut(nil); return }
        withAnimation(Motion.exit) { state.open = false }
        let h = DispatchWorkItem { [weak self] in self?.panel.orderOut(nil) }
        hiding = h
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: h)
    }

    private func showMenu() {
        close(animated: false)
        let m = NSMenu()
        let login = NSMenuItem(title: "Lancer à l’ouverture de session", action: #selector(toggleLogin), keyEquivalent: "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        login.target = self
        m.addItem(login)
        let replace = NSMenuItem(title: "Remplacer celui d’Apple", action: #selector(toggleReplace), keyEquivalent: "")
        replace.state = replaces ? .on : .off
        replace.target = self
        m.addItem(replace)
        if replaces, !takeover.active {
            let allow = NSMenuItem(title: "Autoriser l’accessibilité…", action: #selector(openAccess), keyEquivalent: "")
            allow.target = self
            m.addItem(allow)
        }
        m.addItem(.separator())
        m.addItem(withTitle: "Quitter Mon Centre", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        if let f = trigger { m.popUp(positioning: nil, at: NSPoint(x: f.minX, y: f.minY - 4), in: nil) }
    }

    @objc private func toggleReplace() {
        let on = !replaces
        UserDefaults.standard.set(on, forKey: Self.replaceKey)
        on ? takeover.start() : takeover.stop()
    }
    @objc private func openAccess() { controls.settings("com.apple.preference.security?Privacy_Accessibility") }

    @objc private func toggleLogin() {
        do { if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() } }
        catch { NSAlert(error: error).runModal() }
    }

    /// ⌃⌥C, partout, sans autorisation particulière.
    private func registerHotKey() {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, me in
            let d = Unmanaged<AppDelegate>.fromOpaque(me!).takeUnretainedValue()
            d.state.open ? d.close(animated: false) : d.open(animated: false)
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), nil)
        RegisterEventHotKey(UInt32(kVK_ANSI_C), UInt32(controlKey | optionKey), EventHotKeyID(signature: 0x4343_4E54, id: 1), GetApplicationEventTarget(), 0, &hotKey)
    }
}
