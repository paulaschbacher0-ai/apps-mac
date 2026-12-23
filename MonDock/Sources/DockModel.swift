import AppKit
import SwiftUI

/// Règles d'Emil Kowalski : moins de 300 ms, sortie plus rapide que l'entrée, pas de rebond
/// sur ce qu'on voit des dizaines de fois par jour, ressorts qu'on peut interrompre.
enum Motion {
    static let enter = Animation.spring(duration: 0.25, bounce: 0)
    static let exit = Animation.spring(duration: 0.18, bounce: 0)
    static let list = Animation.spring(duration: 0.28, bounce: 0)
    static let press = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.16)
}

struct DockItem: Identifiable, Equatable {
    let id: String // chemin de l'app
    let name: String
    let icon: NSImage
    var pinned: Bool
    var running: Bool
    var url: URL { URL(fileURLWithPath: id) }
    static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.pinned == b.pinned && a.running == b.running }
}

enum Cell: Identifiable, Equatable {
    case app(DockItem), divider(Int), trash
    var id: String {
        switch self {
        case .app(let i): i.id
        case .divider(let n): "divider-\(n)"
        case .trash: "trash"
        }
    }
}

final class DockModel: ObservableObject {
    static let panelHeight: CGFloat = 190
    static let margin: CGFloat = 6

    @Published private(set) var pins: [String] = []
    @Published private(set) var running: [String] = []
    @Published private(set) var launching = Set<String>()
    @Published private(set) var badges: [String: String] = [:]
    @Published private(set) var shown = true
    @Published private(set) var trashFull = false
    @Published var hovered: String?
    /// App dont l'aperçu est ouvert : son étiquette de nom ferait doublon.
    @Published var previewing: String?
    var onOpen: (() -> Void)?
    @Published var width: CGFloat = 1400
    // Loupe : intensité (0…1) et position du curseur par rapport au centre.
    @Published private(set) var lens: CGFloat = 0
    @Published private(set) var lensX: CGFloat = 0
    var alwaysShown: Bool {
        get { UserDefaults.standard.bool(forKey: "toujours-visible") }
        set { objectWillChange.send(); UserDefaults.standard.set(newValue, forKey: "toujours-visible") }
    }

    private var cache: [String: (String, NSImage)] = [:]
    private var target: CGFloat = 0
    private var velocity: CGFloat = 0
    private var targetX: CGFloat = 0
    private var lastTick: CFTimeInterval = 0
    var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    func start() {
        let d = UserDefaults.standard
        pins = d.stringArray(forKey: "epingles") ?? {
            let list = ["/System/Library/CoreServices/Finder.app"] + AppleDock.pinned().map { $0.standardizedFileURL.path }
            return list.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        }()
        refresh()
        let c = NSWorkspace.shared.notificationCenter
        c.addObserver(forName: NSWorkspace.willLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
            if let p = Self.path(n) { self?.launching.insert(p) }
        }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            c.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                if let p = Self.path(n) { self?.launching.remove(p) }
                self?.refresh()
            }
        }
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            DispatchQueue.global(qos: .utility).async {
                let b = AppleDock.badges()
                // Le contenu de la corbeille est protégé, mais pas son nombre d'éléments (« . », « .. » et .DS_Store exclus).
                var info = stat()
                let full = stat(NSHomeDirectory() + "/.Trash", &info) == 0 && info.st_nlink > 3
                DispatchQueue.main.async { if self?.trashFull != full { self?.trashFull = full } }
                DispatchQueue.main.async { if self?.badges != b { withAnimation(Motion.list) { self?.badges = b } } }
            }
        }.tolerance = 1
    }

    private static func path(_ n: Notification) -> String? {
        (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleURL?.standardizedFileURL.path
    }

    func refresh() {
        var list: [String] = []
        for a in NSWorkspace.shared.runningApplications where a.activationPolicy == .regular {
            if let p = a.bundleURL?.standardizedFileURL.path, !list.contains(p) { list.append(p) }
        }
        // Garde l'ordre d'arrivée des apps déjà affichées.
        let kept = running.filter(list.contains)
        withAnimation(Motion.list) { running = kept + list.filter { !kept.contains($0) } }
    }

    // MARK: - Contenu

    var cells: [Cell] {
        let extra = running.filter { !pins.contains($0) }
        var c = pins.filter { FileManager.default.fileExists(atPath: $0) }.map { Cell.app(item($0, pinned: true)) }
        if !extra.isEmpty { c.append(.divider(0)); c += extra.map { .app(item($0, pinned: false)) } }
        return c + [.divider(1), .trash]
    }

    private func item(_ path: String, pinned: Bool) -> DockItem {
        let info = cache[path] ?? {
            let name = FileManager.default.displayName(atPath: path).replacingOccurrences(of: ".app", with: "")
            let icon = NSWorkspace.shared.icon(forFile: path)
            icon.size = NSSize(width: 128, height: 128)
            return (name, icon)
        }()
        cache[path] = info
        return DockItem(id: path, name: info.0, icon: info.1, pinned: pinned, running: running.contains(path))
    }

    // MARK: - Actions

    func open(_ i: DockItem) {
        onOpen?()
        let c = NSWorkspace.OpenConfiguration()
        c.activates = true
        if !i.running { launching.insert(i.id) }
        // Rouvrir une app déjà lancée ramène aussi ses fenêtres réduites.
        NSWorkspace.shared.openApplication(at: i.url, configuration: c) { [weak self] _, _ in
            DispatchQueue.main.async { self?.launching.remove(i.id) }
        }
    }

    func apps(_ i: DockItem) -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.standardizedFileURL.path == i.id }
    }

    func pin(_ path: String, _ on: Bool) {
        withAnimation(Motion.list) {
            if on { if !pins.contains(path) { pins.append(path) } } else { pins.removeAll { $0 == path } }
        }
        savePins()
    }

    func move(_ path: String, onto other: String) {
        guard path != other, let a = pins.firstIndex(of: path), let b = pins.firstIndex(of: other) else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        withAnimation(Motion.list) { pins.insert(pins.remove(at: a), at: b) }
    }
    func savePins() { UserDefaults.standard.set(pins, forKey: "epingles") }

    func drop(_ urls: [URL], on i: DockItem) {
        let c = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open(urls, withApplicationAt: i.url, configuration: c)
    }

    // MARK: - Géométrie

    /// Taille des icônes, réduite si l'écran est trop étroit.
    var base: CGFloat {
        let c = cells, dividers = CGFloat(c.filter { if case .divider = $0 { true } else { false } }.count)
        return min(54, (width * 0.86 - dividers * 17) / max(1, CGFloat(c.count) - dividers) - 6)
    }
    private func cellWidth(_ c: Cell) -> CGFloat { if case .divider = c { 17 } else { base + 6 } }

    /// Agrandissement de chaque case selon sa distance au curseur, calculé sur la disposition au repos.
    func scales() -> [CGFloat] {
        let c = cells, w = c.map(cellWidth), total = w.reduce(0, +)
        guard lens > 0.001 else { return c.map { _ in 1 } }
        let reach = (base + 6) * 2.6
        var x = -total / 2
        // Deux passes : la largeur agrandie sert à replacer le curseur sur la disposition au repos.
        func compute(_ cursor: CGFloat) -> [CGFloat] {
            x = -total / 2
            return zip(c, w).map { cell, width in
                defer { x += width }
                if case .divider = cell { return 1 }
                let d = abs(cursor - (x + width / 2))
                return d < reach ? 1 + 0.5 * lens * (1 + cos(.pi * d / reach)) / 2 : 1
            }
        }
        let first = compute(lensX)
        let grown = zip(first, w).reduce(0) { $0 + $1.0 * $1.1 }
        return compute(lensX * total / grown)
    }

    var size: CGSize {
        let s = scales(), w = zip(cells, s).reduce(0) { $0 + cellWidth($1.0) * $1.1 }
        return CGSize(width: w + 16, height: base + 22)
    }

    /// Centre d'une icône par rapport au milieu de l'écran, loupe comprise.
    func centre(_ id: String) -> CGFloat {
        let c = cells, w = zip(c, scales()).map { cellWidth($0) * $1 }
        guard let i = c.firstIndex(where: { $0.id == id }) else { return 0 }
        return -w.reduce(0, +) / 2 + w[..<i].reduce(0, +) + w[i] / 2
    }

    // MARK: - Loupe et affichage

    func point(_ x: CGFloat?) {
        if let x { if target == 0 && lens < 0.05 { lensX = x }; targetX = x }
        target = x == nil || reduceMotion ? 0 : 1
        if x == nil { hovered = nil }
    }

    /// Avance le ressort d'une image. Renvoie faux quand tout est immobile.
    func tick(_ now: CFTimeInterval) -> Bool {
        let dt = CGFloat(min(1 / 30, lastTick == 0 ? 1 / 60 : now - lastTick))
        lastTick = now
        let k: CGFloat = target == 0 ? 420 : 320
        velocity += ((target - lens) * k - velocity * 2 * k.squareRoot()) * dt
        let next = lens + velocity * dt, nx = lensX + (targetX - lensX) * (1 - exp(-dt * 40))
        if abs(next - target) < 0.002, abs(velocity) < 0.02, abs(nx - targetX) < 0.2 {
            if lens != target { lens = target }
            if lensX != targetX { lensX = targetX }
            velocity = 0; lastTick = 0
            return false
        }
        lens = max(0, next); lensX = nx
        return true
    }

    func show(_ on: Bool) {
        guard on != shown else { return }
        withAnimation(on ? Motion.enter : Motion.exit) { shown = on }
    }
}
