import AppKit
import ApplicationServices

/// Prend la place du centre de contrôle d'Apple : un clic sur son icône ouvre le nôtre.
/// macOS ne permet pas de retirer cette icône ; ⌥-clic continue d'ouvrir celui d'Apple.
/// Rien n'est modifié dans le système : quitter l'app rend l'icône à Apple.
final class Takeover {
    var onClick: (() -> Void)?
    var onMenu: (() -> Void)?
    var onChange: ((Bool) -> Void)?
    private(set) var active = false
    /// Cadre de l'icône, origine en haut à gauche de l'écran principal.
    private var icon: CGRect?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var timer: Timer?
    private var swallowUp = false
    private static let identifier = "com.apple.menuextra.controlcenter"
    private let everything = AXUIElementCreateSystemWide()

    /// Cadre pour AppKit (origine en bas).
    var frame: NSRect? {
        guard active, let icon, let main = NSScreen.screens.first else { return nil }
        return NSRect(x: icon.minX, y: main.frame.maxY - icon.maxY, width: icon.width, height: icon.height)
    }

    func start() {
        AXUIElementSetMessagingTimeout(everything, 0.25)
        if !AXIsProcessTrusted() {
            AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        }
        update()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.update() }
        timer?.tolerance = 1
    }

    func stop() {
        timer?.invalidate(); timer = nil
        closeTap()
        set(false)
    }

    private func set(_ on: Bool) { if active != on { active = on; onChange?(on) } }

    /// L'icône se déplace quand la barre change, et l'accord peut arriver ou être retiré à tout moment.
    private func update() {
        guard AXIsProcessTrusted() else { closeTap(); set(false); return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let found = Self.locate()
            DispatchQueue.main.async {
                guard let self, self.timer != nil else { return }
                // Barre masquée (plein écran) : on garde la dernière position connue.
                if let found { self.icon = found }
                guard self.icon != nil else { return }
                if self.tap == nil { self.openTap() }
                self.set(self.tap != nil)
            }
        }
    }

    private static func get(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, key as CFString, &v) == .success ? v : nil
    }

    private static func locate() -> CGRect? {
        for id in ["com.apple.MenuBarAgent", "com.apple.controlcenter"] {
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first else { continue }
            let e = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(e, 1)
            guard let bar = get(e, "AXExtrasMenuBar") else { continue }
            for group in get(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                for item in [group] + (get(group, kAXChildrenAttribute) as? [AXUIElement] ?? []) where get(item, kAXIdentifierAttribute) as? String == identifier {
                    var r = CGRect.zero
                    guard let f = get(group, "AXFrame"), AXValueGetValue(f as! AXValue, .cgRect, &r), r.width > 0 else { continue }
                    // La surface cliquable déborde un peu du dessin.
                    return r.insetBy(dx: -5, dy: 0)
                }
            }
        }
        return nil
    }

    private func openTap() {
        let mask = [CGEventType.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp].reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue }
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: { _, type, event, me in
            Unmanaged<Takeover>.fromOpaque(me!).takeUnretainedValue().handle(type, event) ? nil : Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap else { return }
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    private func closeTap() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        tap = nil; source = nil; swallowUp = false
    }

    /// Vrai si le clic est pour nous et ne doit pas atteindre l'icône d'Apple.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        case .leftMouseUp, .rightMouseUp:
            defer { swallowUp = false }
            return swallowUp
        case .leftMouseDown, .rightMouseDown:
            guard let icon, icon.contains(event.location), !event.flags.contains(.maskAlternate), iconIsVisible(at: event.location) else { return false }
            swallowUp = true
            let action = type == .leftMouseDown ? onClick : onMenu
            DispatchQueue.main.async { action?() }
            return true
        default: return false
        }
    }

    /// En plein écran, une app peut occuper cet endroit : dans ce cas le clic lui revient.
    private func iconIsVisible(at p: CGPoint) -> Bool {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(everything, Float(p.x), Float(p.y), &hit) == .success, let hit else { return false }
        var pid: pid_t = 0
        AXUIElementGetPid(hit, &pid)
        let owner = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        return owner == "com.apple.MenuBarAgent" || owner == "com.apple.controlcenter"
    }
}
