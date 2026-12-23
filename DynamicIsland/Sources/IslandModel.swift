import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI

enum Page: Int, CaseIterable, Identifiable {
    case music, sound, timer, shelf, status, claude
    var id: Int { rawValue }
    var symbol: String { ["music.note", "slider.vertical.3", "timer", "tray.fill", "bolt.fill", "mic.fill"][rawValue] }
    var title: String { ["Musique", "Son des apps", "Minuteur", "Étagère", "État du Mac", "Claude"][rawValue] }
}

enum Activity: Equatable { case music, timer, mic, camera }

struct IslandAlert: Equatable {
    var symbol: String, title: String, value: String, tint: Color
    var id = UUID()
}

enum Motion {
    // L'ouverture a un léger rebond ; la fermeture est plus rapide et sans rebond.
    static let open = Animation.spring(duration: 0.42, bounce: 0.2)
    static let close = Animation.spring(duration: 0.3, bounce: 0)
    static let page = Animation.spring(duration: 0.38, bounce: 0.12)
    static let press = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.16)
}

final class IslandModel: ObservableObject {
    static let panelSize = CGSize(width: 760, height: 320)
    static let openSize = CGSize(width: 580, height: 232)

    let mixer = AudioMixer()
    let music = NowPlaying()
    let battery = Battery()
    let countdown = Countdown()
    let shelf = Shelf()
    let devices = Devices()
    let voice = Voice()
    let keys = HotKeys()
    private var pointerInside = false
    /// L'île a le clavier : elle reste ouverte même si le curseur s'en va.
    var typing = false
    var releaseKeyboard: () -> Void = {}
    private var linger: DispatchWorkItem?

    @Published private(set) var expanded = false
    @Published private(set) var hovering = false
    @Published private(set) var alert: IslandAlert?
    @Published private(set) var page = Page.music
    @Published var drag: CGFloat = 0
    @Published private(set) var cameraOn = false
    @Published var notch = CGSize(width: 180, height: 32)

    private var bag = Set<AnyCancellable>()
    private var dwell: DispatchWorkItem?
    private var leave: DispatchWorkItem?
    private var closedAt = Date.distantPast
    private var alertEnd: DispatchWorkItem?

    init() {
        for p in [mixer.objectWillChange, music.objectWillChange, countdown.objectWillChange] {
            p.receive(on: DispatchQueue.main).sink { [weak self] in
                withAnimation(Motion.open) { self?.objectWillChange.send() }
            }.store(in: &bag)
        }
    }

    func start() {
        mixer.onBluetoothOutput = { [weak self] in
            // Les niveaux arrivent un peu après la connexion.
            let name = $0
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                self?.devices.refresh(force: true) {
                    let level = self?.devices.headphones?.lowest
                    self?.show(.init(symbol: name.localizedCaseInsensitiveContains("airpods") ? "airpodspro" : "headphones",
                                     title: name, value: level.map { "\($0) %" } ?? "Connecté", tint: .green), for: 3.5)
                }
            }
        }
        battery.onPlug = { [weak self] in
            guard let self else { return }
            self.show(.init(symbol: "bolt.fill", title: "En charge", value: "\(self.battery.level) %", tint: .green))
        }
        battery.onLow = { [weak self] in
            guard let self else { return }
            self.show(.init(symbol: "battery.25percent", title: "Batterie faible", value: "\(self.battery.level) %", tint: .red))
        }
        countdown.onDone = { [weak self] in
            for i in 0..<3 { DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 1.2) { NSSound(named: "Glass")?.play() } }
            self?.show(.init(symbol: "timer", title: "Minuteur", value: "Terminé", tint: .orange), for: 6)
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            self?.show(.init(symbol: "lock.open.fill", title: "Déverrouillé", value: "", tint: .white), for: 1.6)
        }
        startVoice()
        mixer.start(); music.start(); battery.start(); devices.start()
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            DispatchQueue.global(qos: .utility).async {
                let on = CameraWatch.inUse()
                DispatchQueue.main.async { if self?.cameraOn != on { withAnimation(Motion.open) { self?.cameraOn = on } } }
            }
        }.tolerance = 0.5
    }

    func startVoice() {
        voice.isMusicPlaying = { [weak self] in self?.music.track?.playing == true }
        voice.isTyping = { [weak self] in self?.typing == true }
        voice.toggleMusic = { [weak self] in self?.music.toggle() }
        voice.onStart = { [weak self] in self?.showVoice() }
        voice.onActive = { [weak self] on in
            // Échap n'est réservé que pendant l'échange, puis rendu aux autres apps.
            on ? self?.keys.set(2, key: kVK_Escape) { self?.voice.cancel() } : self?.keys.remove(2)
        }
        voice.onEnd = { [weak self] in self?.lingerThenClose() }
        keys.set(3, key: kVK_ANSI_E, modifiers: controlKey | optionKey) { [weak self] in
            guard let self else { return }
            self.typing ? self.close() : self.voice.compose()
        }
        keys.set(1, key: kVK_ANSI_V, modifiers: controlKey | optionKey) { [weak self] in self?.voice.trigger() }
    }

    /// Au clavier, l'île s'ouvre sans animation : la réponse au geste doit être immédiate.
    private func showVoice() {
        linger?.cancel(); linger = nil
        leave?.cancel(); leave = nil
        dwell?.cancel()
        page = .claude; drag = 0; alert = nil; expanded = true
    }

    /// Laisse le temps de relire, puis referme si le curseur n'est pas sur l'île.
    private func lingerThenClose() {
        linger?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.linger = nil
            if !self.pointerInside, !self.voice.isActive, !self.typing { self.close() }
        }
        linger = w
        DispatchQueue.main.asyncAfter(deadline: .now() + (voice.phase == .idle ? 0.1 : 8), execute: w)
    }

    // MARK: - Activités

    /// La première occupe l'île, la seconde passe dans la bulle détachée.
    var activities: [Activity] {
        var a: [Activity] = []
        if music.isLive { a.append(.music) }
        if countdown.isActive { a.append(.timer) }
        if cameraOn { a.append(.camera) } else if mixer.micApp != nil { a.append(.mic) }
        return a
    }

    func show(_ a: IslandAlert, for seconds: Double = 2.8) {
        alertEnd?.cancel()
        withAnimation(Motion.open) { alert = a }
        let end = DispatchWorkItem { [weak self] in withAnimation(Motion.close) { self?.alert = nil } }
        alertEnd = end
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: end)
    }

    // MARK: - Survol

    /// Effleurer gonfle l'île ; rester dessus ouvre l'aperçu.
    func hover(_ inside: Bool) {
        pointerInside = inside
        if inside {
            leave?.cancel(); leave = nil
            guard !hovering else { return }
            withAnimation(Motion.open) { hovering = true }
            let d = DispatchWorkItem { [weak self] in self?.open() }
            dwell = d
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: d)
        } else {
            dwell?.cancel()
            guard hovering || expanded, leave == nil, !voice.isActive, !typing, linger == nil else { return }
            let l = DispatchWorkItem { [weak self] in self?.close() }
            leave = l
            DispatchQueue.main.asyncAfter(deadline: .now() + (expanded ? 0.22 : 0.05), execute: l)
        }
    }

    func open(_ target: Page? = nil) {
        dwell?.cancel()
        guard !expanded else { return }
        page = target ?? pageToOpen
        devices.refresh()
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        withAnimation(Motion.open) { expanded = true; alert = nil }
    }

    /// L'aperçu agrandit ce que l'île montrait déjà ; revenir vite retrouve la page quittée.
    private var pageToOpen: Page {
        if voice.isActive { return .claude }
        if Date().timeIntervalSince(closedAt) < 20 { return page }
        switch activities.first {
        case .music: return .music
        case .timer: return .timer
        case .mic, .camera: return .status
        case nil: return page == .music && music.track == nil && mixer.apps.contains(where: \.playing) ? .sound : page
        }
    }

    func close() {
        if expanded { closedAt = Date() }
        voice.wantsFocus = false
        leave?.cancel(); leave = nil
        withAnimation(Motion.close) { expanded = false; hovering = false; drag = 0 }
        if typing { releaseKeyboard() }
    }

    func go(_ p: Page) {
        if p != page { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
        withAnimation(Motion.page) { page = p; drag = 0 }
        if p != .claude, typing { releaseKeyboard() }
    }

    /// Fin du balayage : la vitesse compte autant que la distance.
    func endSwipe(velocity: CGFloat) {
        let step = drag < 0 ? 1 : -1
        let enough = abs(drag) > Self.openSize.width * 0.3 || (abs(velocity) > 0.11 && abs(drag) > 24 && velocity * drag > 0)
        go(enough ? Page(rawValue: page.rawValue + step) ?? page : page)
    }

    /// Résistance croissante au-delà de la première et de la dernière page.
    func swipe(_ total: CGFloat) {
        let atEdge = (page == .music && total > 0) || (page == Page.allCases.last && total < 0)
        drag = atEdge ? (total < 0 ? -1 : 1) * 60 * (1 - exp(-abs(total) / 160)) : total
    }

    /// La lumière d'ouverture reprend la couleur de ce qui se passe.
    var glowTint: Color {
        if page == .claude { return VoicePage.tint }
        if music.track?.playing == true { return music.accent }
        return countdown.isActive ? .orange : Color(red: 0.45, green: 0.65, blue: 1)
    }

    // MARK: - Dimensions

    var earWidth: CGFloat { alert != nil ? 124 : (activities.isEmpty ? 0 : (activities[0] == .timer ? 58 : 40)) }
    var hasBubble: Bool { !expanded && alert == nil && activities.count > 1 }

    var size: CGSize {
        if expanded { return Self.openSize }
        let grow: CGFloat = hovering ? 1 : 0
        return CGSize(width: notch.width + 2 * earWidth + 12 * grow, height: notch.height + 5 * grow)
    }
}
