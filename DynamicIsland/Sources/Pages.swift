import ServiceManagement
import SwiftUI

struct ExpandedView: View {
    @ObservedObject var model: IslandModel
    private let width = IslandModel.openSize.width

    var body: some View {
        VStack(spacing: 0) {
            header.frame(height: max(32, model.notch.height))
            HStack(spacing: 0) {
                ForEach(Page.allCases) { p in
                    page(p)
                        .padding(.horizontal, 26)
                        .padding(.top, 10).padding(.bottom, 18)
                        .frame(width: width)
                        .opacity(p == model.page ? 1 : 0.35)
                        .accessibilityHidden(p != model.page)
                }
            }
            .offset(x: -CGFloat(model.page.rawValue) * width + model.drag)
            .frame(width: width, alignment: .leading)
            .frame(maxHeight: .infinity)
            .clipped()
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            model.go(.shelf)
            return model.shelf.accept(providers)
        }
    }

    @ViewBuilder private func page(_ p: Page) -> some View {
        switch p {
        case .music: MusicPage(music: model.music)
        case .sound: SoundPage(mixer: model.mixer)
        case .timer: TimerPage(countdown: model.countdown)
        case .shelf: ShelfPage(shelf: model.shelf)
        case .status: StatusPage(model: model, battery: model.battery, mixer: model.mixer, devices: model.devices)
        case .claude: VoicePage(voice: model.voice)
        }
    }

    private var header: some View {
        HStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(Page.allCases) { p in
                    Button { model.go(p) } label: {
                        Image(systemName: p.symbol)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white.opacity(p == model.page ? 1 : 0.4))
                            .frame(width: 27, height: 24)
                            .background(Capsule().fill(.white.opacity(p == model.page ? 0.16 : 0)))
                    }
                    .buttonStyle(PressStyle())
                    .help(p.title).accessibilityLabel(p.title)
                    .accessibilityAddTraits(p == model.page ? .isSelected : [])
                }
            }
            Spacer()
            HStack(spacing: 10) {
                BatteryLabel(battery: model.battery)
                OptionsMenu()
            }
        }
        .padding(.horizontal, 20)
    }
}

struct BatteryLabel: View {
    @ObservedObject var battery: Battery
    var body: some View {
        HStack(spacing: 4) {
            if battery.plugged { Image(systemName: "bolt.fill").font(.system(size: 9)) }
            Text("\(battery.level) %").monospacedDigit()
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(battery.plugged ? .green : (battery.level <= 20 ? .red : .white.opacity(0.7)))
    }
}

struct OptionsMenu: View {
    @AppStorage(OpeningGlow.key) private var glow = true
    var body: some View {
        Menu {
            Button(SMAppService.mainApp.status == .enabled ? "Ne plus lancer à l’ouverture" : "Lancer à l’ouverture de session") {
                do {
                    if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
                    else { try SMAppService.mainApp.register() }
                } catch { NSAlert(error: error).runModal() }
            }
            Toggle("Effet de lumière à l’ouverture", isOn: $glow)
            Divider()
            Button("Quitter Dynamic Island") { NSApp.terminate(nil) }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 12, weight: .bold)).foregroundStyle(.white.opacity(0.7))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .frame(width: 24, height: 24)
        .accessibilityLabel("Options")
    }
}

// MARK: - Musique

struct MusicPage: View {
    @ObservedObject var music: NowPlaying
    @Local private var scrub: Double?

    var body: some View {
        if let t = music.track {
            HStack(spacing: 20) {
                Artwork(image: music.artwork, size: 132, radius: 20)
                    .shadow(color: music.accent.opacity(0.35), radius: 16)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.title).font(.system(size: 17, weight: .semibold))
                            Text([t.artist, music.source].filter { !$0.isEmpty }.joined(separator: " · ")).font(.system(size: 14)).foregroundStyle(.white.opacity(0.6))
                        }
                        .lineLimit(1)
                        Spacer(minLength: 12)
                        Waveform(playing: t.playing, tint: music.accent).frame(width: 24, height: 20)
                    }
                    Spacer(minLength: 8)
                    TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
                        let now = scrub ?? t.elapsed(at: ctx.date)
                        VStack(spacing: 4) {
                            Bar(value: t.duration > 0 ? now / t.duration : 0, tint: .white, label: "Position") { v, done in
                                scrub = done ? nil : v * t.duration
                                if done { music.seek(v * t.duration) }
                            }
                            HStack {
                                Text(clock(now)); Spacer(); Text("-" + clock(t.duration - now))
                            }
                            .font(.system(size: 11, weight: .medium)).monospacedDigit()
                            .foregroundStyle(.white.opacity(0.5))
                        }
                    }
                    Spacer(minLength: 4)
                    HStack(spacing: 26) {
                        control("backward.fill", 20, "Précédent") { music.previous() }
                        control(t.playing ? "pause.fill" : "play.fill", 28, t.playing ? "Pause" : "Lecture") { music.toggle() }
                        control("forward.fill", 20, "Suivant") { music.next() }
                    }
                    .frame(maxWidth: .infinity)
                }
                .frame(height: 140)
            }
        } else {
            Empty(symbol: "music.note", title: "Rien en lecture",
                  text: "Lance un morceau dans Deezer, Spotify, Apple Music ou ton navigateur.")
        }
    }

    private func control(_ symbol: String, _ size: CGFloat, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 44, height: 40)
        }
        .buttonStyle(PressStyle()).accessibilityLabel(label)
    }
}

func openPrivacy(_ pane: String) {
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)") { NSWorkspace.shared.open(url) }
}

struct Empty: View {
    let symbol: String, title: String, text: String
    var action: (String, () -> Void)?
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 26)).foregroundStyle(.white.opacity(0.4)).padding(.bottom, 4)
            Text(title).font(.system(size: 15, weight: .semibold))
            Text(text).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)).multilineTextAlignment(.center)
            if let action { Pill(action.0, action: action.1).padding(.top, 4) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct Pill: View {
    let title: String, tint: Color
    let action: () -> Void
    init(_ title: String, tint: Color = .white, action: @escaping () -> Void) { self.title = title; self.tint = tint; self.action = action }
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(tint)
                .padding(.horizontal, 14).frame(height: 30)
                .background(Capsule().fill(tint.opacity(0.18)))
        }
        .buttonStyle(PressStyle())
    }
}

/// Barre façon iOS : on l'attrape n'importe où, elle épaissit sous le doigt.
struct Bar: View {
    let value: Double
    let tint: Color
    let label: String
    var mark: Double?
    let change: (Double, Bool) -> Void
    @Local private var active = false
    @Local private var over = false

    var body: some View {
        GeometryReader { geo in
            let h: CGFloat = active ? 10 : (over ? 8 : 6)
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.18))
                Rectangle().fill(tint).frame(width: geo.size.width * min(1, max(0, value)))
                if let mark {
                    Rectangle().fill(.black.opacity(0.55)).frame(width: 2).offset(x: geo.size.width * mark - 1)
                }
            }
            .frame(height: h).clipShape(Capsule())
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { active = true; change(min(1, max(0, $0.location.x / geo.size.width)), false) }
                .onEnded { active = false; change(min(1, max(0, $0.location.x / geo.size.width)), true) })
            .onHover { over = $0 }
            .animation(Motion.press, value: active)
            .animation(Motion.press, value: over)
        }
        .frame(height: 20)
        .accessibilityElement().accessibilityLabel(label).accessibilityValue("\(Int(value * 100)) %")
        .accessibilityAdjustableAction { change(min(1, max(0, value + ($0 == .increment ? 0.05 : -0.05))), true) }
    }
}

// MARK: - Son des apps

struct SoundPage: View {
    @ObservedObject var mixer: AudioMixer

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: "laptopcomputer").font(.system(size: 14)).frame(width: 28)
                Text(mixer.outputName).font(.system(size: 13, weight: .semibold)).lineLimit(1).frame(width: 118, alignment: .leading)
                if mixer.masterAvailable {
                    Bar(value: Double(mixer.masterVolume), tint: .white, label: "Volume général") { v, _ in mixer.setMaster(Float(v)) }
                    percent(mixer.masterVolume)
                } else {
                    Text("Volume réglé sur l’appareil").font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
                    Spacer()
                }
                Color.clear.frame(width: 60, height: 1)
            }
            Rectangle().fill(.white.opacity(0.1)).frame(height: 1)
            if mixer.needsPermission { permission }
            if mixer.apps.isEmpty {
                Text("Les apps qui jouent du son apparaîtront ici.")
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 6) { ForEach(mixer.apps) { row($0) } }
                }
            }
        }
        .animation(Motion.close, value: mixer.apps)
    }

    private var permission: some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            Text("Autorise l’enregistrement audio du système.").font(.system(size: 12))
            Spacer()
            Pill("Réglages") { openPrivacy("ScreenCapture") }
        }
    }

    private func percent(_ v: Float) -> some View {
        Text("\(Int((v * 100).rounded())) %").font(.system(size: 12, weight: .medium)).monospacedDigit()
            .foregroundStyle(.white.opacity(0.6)).frame(width: 44, alignment: .trailing)
    }

    private func row(_ app: AudioApp) -> some View {
        let s = mixer.sound(app.id)
        return HStack(spacing: 12) {
            Image(nsImage: app.icon).resizable().frame(width: 28, height: 28)
            Text(app.name).font(.system(size: 13, weight: .medium)).lineLimit(1).frame(width: 118, alignment: .leading)
            // La barre va jusqu'à 150 % ; le repère marque 100 %.
            Bar(value: Double(s.muted ? 0 : s.volume) / 1.5, tint: s.muted ? .gray : .white, label: "Volume de \(app.name)", mark: 1 / 1.5) { v, _ in
                var volume = Float(v * 1.5)
                if abs(volume - 1) < 0.035 {
                    if s.volume != 1 { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) }
                    volume = 1
                }
                mixer.set(app.id) { $0.volume = volume; $0.muted = false }
            }
            percent(s.muted ? 0 : s.volume)
            HStack(spacing: 4) {
                small(s.muted ? "speaker.slash.fill" : "speaker.wave.2.fill", on: s.muted, tint: .red,
                      label: s.muted ? "Réactiver \(app.name)" : "Couper \(app.name)") { mixer.set(app.id) { $0.muted.toggle() } }
                small(s.tone.symbol, on: s.tone != .normal, tint: .cyan, label: "Tonalité : \(s.tone.label)") {
                    mixer.set(app.id) { $0.tone = Tone(rawValue: ($0.tone.rawValue + 1) % Tone.allCases.count)! }
                }
            }
        }
        .frame(height: 34)
        .opacity(app.playing || !s.isNeutral ? 1 : 0.55)
    }

    private func small(_ symbol: String, on: Bool, tint: Color, label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                .foregroundStyle(on ? tint : .white.opacity(0.7))
                .frame(width: 28, height: 28)
                .background(Circle().fill(on ? tint.opacity(0.22) : .white.opacity(0.1)))
        }
        .buttonStyle(PressStyle()).help(label).accessibilityLabel(label)
    }
}

// MARK: - Minuteur

struct TimerPage: View {
    @ObservedObject var countdown: Countdown
    var body: some View {
        if countdown.isActive {
            HStack(spacing: 28) {
                ZStack {
                    TimerRing(countdown: countdown, size: 124, line: 8)
                    TimerText(countdown: countdown).font(.system(size: 28, weight: .semibold, design: .rounded))
                }
                VStack(alignment: .leading, spacing: 14) {
                    Text(countdown.isPaused ? "En pause" : "Minuteur en cours").font(.system(size: 15, weight: .semibold))
                    HStack(spacing: 8) {
                        Pill(countdown.isPaused ? "Reprendre" : "Pause", tint: .orange) { countdown.toggle() }
                        Pill("+1 min") { countdown.add(60) }
                        Pill("Annuler") { countdown.cancel() }
                    }
                }
                Spacer()
            }
            .frame(maxHeight: .infinity)
        } else {
            VStack(spacing: 18) {
                Text("Lancer un minuteur").font(.system(size: 15, weight: .semibold))
                HStack(spacing: 14) {
                    ForEach([1, 5, 10, 25, 60], id: \.self) { m in
                        Button { countdown.start(Double(m) * 60) } label: {
                            VStack(spacing: 0) {
                                Text("\(m)").font(.system(size: 24, weight: .semibold, design: .rounded))
                                Text("min").font(.system(size: 11)).opacity(0.7)
                            }
                            .foregroundStyle(.orange)
                            .frame(width: 72, height: 72)
                            .background(Circle().fill(.orange.opacity(0.18)))
                        }
                        .buttonStyle(PressStyle()).accessibilityLabel("\(m) minutes")
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Batteries et état du Mac

struct StatusPage: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var battery: Battery
    @ObservedObject var mixer: AudioMixer
    @ObservedObject var devices: Devices

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                LevelRing(symbol: "laptopcomputer", name: "Mac", level: battery.level, charging: battery.plugged, detail: macDetail)
                if let phone = devices.phone {
                    LevelRing(symbol: "iphone", name: "iPhone", level: phone.level, charging: phone.charging, detail: phone.level == nil ? devices.phoneNote : nil)
                }
                if let h = devices.headphones {
                    if let main = h.main { LevelRing(symbol: "headphones", name: h.name, level: main) }
                    if h.left != nil || h.right != nil {
                        LevelRing(symbol: "airpod.left", name: "Gauche", level: h.left)
                        LevelRing(symbol: "airpod.right", name: "Droit", level: h.right)
                    }
                    if let box = h.box { LevelRing(symbol: "airpods.chargingcase", name: "Boîtier", level: box) }
                } else if devices.hasAirPods {
                    LevelRing(symbol: "airpodspro", name: "AirPods", level: nil, detail: "Non connectés")
                }
            }
            Spacer(minLength: 6)
            HStack(spacing: 0) {
                line("hifispeaker.fill", mixer.outputName)
                line("mic.fill", mixer.micApp ?? "Micro inactif", mixer.micApp != nil ? .orange : nil)
                line("video.fill", model.cameraOn ? "Caméra active" : "Caméra inactive", model.cameraOn ? .green : nil)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var macDetail: String? {
        guard let m = battery.minutes else { return nil }
        let time = m >= 60 ? "\(m / 60) h \(String(format: "%02d", m % 60))" : "\(m) min"
        return battery.charging ? "Pleine dans \(time)" : "Reste \(time)"
    }

    private func line(_ symbol: String, _ value: String, _ tint: Color? = nil) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(tint ?? .white.opacity(0.5))
            Text(value).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Anneau de batterie, comme le widget Batteries de l'iPhone.
struct LevelRing: View {
    let symbol: String, name: String
    let level: Int?
    var charging = false
    var detail: String?

    var body: some View {
        let tint: Color = (level ?? 100) <= 20 && !charging ? .red : .green
        VStack(spacing: 3) {
            ZStack {
                Circle().stroke(.white.opacity(0.15), lineWidth: 6)
                Circle().trim(from: 0, to: Double(level ?? 0) / 100)
                    .stroke(tint, style: .init(lineWidth: 6, lineCap: .round)).rotationEffect(.degrees(-90))
                    .opacity(level == nil ? 0 : 1)
                Image(systemName: symbol).font(.system(size: 22)).foregroundStyle(.white.opacity(level == nil ? 0.4 : 1))
            }
            .frame(width: 66, height: 66)
            .padding(.bottom, 4)
            HStack(spacing: 2) {
                if charging { Image(systemName: "bolt.fill").font(.system(size: 10)).foregroundStyle(.green) }
                Text(level.map { "\($0) %" } ?? "–").font(.system(size: 14, weight: .semibold)).monospacedDigit()
            }
            Text(detail ?? name).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name).accessibilityValue(level.map { "\($0) %\(charging ? ", en charge" : "")" } ?? (detail ?? "Inconnue"))
    }
}
