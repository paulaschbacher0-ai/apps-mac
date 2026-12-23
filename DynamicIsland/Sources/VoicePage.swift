import AppKit
import SwiftUI

struct VoicePage: View {
    @ObservedObject var voice: Voice
    static let tint = Color(red: 0.85, green: 0.47, blue: 0.34)

    var body: some View {
        Group {
            switch voice.phase {
            case .idle: idle
            case .listening: listening
            case .thinking, .answering, .done: conversation
            case .failed(let p): problem(p)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var idle: some View {
        VStack(spacing: 14) {
            Text("Que veux-tu savoir ?").font(.system(size: 17, weight: .semibold))
            Composer(voice: voice)
            Text("⌃⌥E pour écrire, ⌃⌥V pour parler").font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
        }
    }

    private var listening: some View {
        VStack(spacing: 12) {
            LevelBars(meter: voice.meter).frame(width: 120, height: 34)
            Text(voice.heard.isEmpty ? "Je t’écoute…" : voice.heard)
                .font(.system(size: 17, weight: .semibold)).multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(voice.heard.isEmpty ? 0.5 : 1))
                .lineLimit(3).truncationMode(.head)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 8) {
                Pill("Annuler") { voice.cancel() }
                if !voice.heard.isEmpty { Pill("Envoyer", tint: Self.tint) { voice.trigger() } }
            }
        }
    }

    private var conversation: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(voice.heard).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
            if voice.phase == .thinking {
                HStack(spacing: 8) {
                    Image(systemName: "sparkle").foregroundStyle(Self.tint).symbolEffect(.pulse, options: .repeating)
                    Text("Claude réfléchit…").foregroundStyle(.white.opacity(0.6))
                }
                .font(.system(size: 17, weight: .semibold))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                Lines(voice: voice)
            }
            HStack(spacing: 8) {
                if voice.silent, voice.phase != .done {
                    Label("Le son du Mac est coupé", systemImage: "speaker.slash.fill")
                        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
                }
                if voice.phase == .done {
                    if !voice.aloud {
                        Button { voice.readAloud() } label: {
                            Image(systemName: "speaker.wave.2.fill").font(.system(size: 13, weight: .semibold))
                                .frame(width: 34, height: 34).background(Circle().fill(.white.opacity(0.12)))
                        }
                        .buttonStyle(PressStyle()).help("Écouter la réponse").accessibilityLabel("Écouter la réponse")
                    }
                    Composer(voice: voice)
                } else {
                    Spacer()
                    Pill("Arrêter") { voice.cancel() }.frame(height: 34)
                }
            }
        }
    }

    @ViewBuilder private func problem(_ p: Voice.Problem) -> some View {
        switch p {
        case .microphone:
            Empty(symbol: "mic.slash.fill", title: "Micro non autorisé", text: "Autorise Dynamic Island dans Confidentialité, Microphone.",
                  action: ("Ouvrir les réglages", { openPrivacy("Microphone") }))
        case .speech:
            Empty(symbol: "waveform.slash", title: "Reconnaissance vocale non autorisée", text: "Autorise Dynamic Island dans Confidentialité, Reconnaissance vocale.",
                  action: ("Ouvrir les réglages", { openPrivacy("SpeechRecognition") }))
        case .nothingHeard:
            Empty(symbol: "ear", title: "Je n’ai rien entendu", text: "Parle juste après avoir lancé l’écoute.", action: ("Réessayer", { voice.trigger() }))
        case .claude(.signedOut):
            Empty(symbol: "person.crop.circle.badge.exclamationmark", title: "Claude n’est pas connecté",
                  text: "Connecte ton compte une fois dans le Terminal, puis repose ta question.", action: ("Se connecter", Self.signIn))
        case .claude(.missing):
            Empty(symbol: "questionmark.circle", title: "Claude Code est introuvable", text: "L’île utilise la commande « claude », qui n’est pas installée.")
        case .claude(.other(let t)), .other(let t):
            Empty(symbol: "exclamationmark.triangle.fill", title: "Ça n’a pas marché", text: t, action: ("Réessayer", { voice.trigger() }))
        }
    }

    /// Ouvre la connexion officielle dans le Terminal ; l'app ne voit jamais les identifiants.
    private static func signIn() {
        guard let binary = ClaudeLink.binary else { return }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Connexion à Claude.command")
        let quoted = "'" + binary.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        guard (try? "#!/bin/zsh\nexec \(quoted) auth login\n".write(to: file, atomically: true, encoding: .utf8)) != nil else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        NSWorkspace.shared.open(file)
    }
}

/// Champ de texte ; le bouton passe du micro à l'envoi dès qu'on écrit, comme dans Messages.
private struct Composer: View {
    @ObservedObject var voice: Voice
    @FocusState private var focused: Bool

    var body: some View {
        let writing = !voice.draft.trimmingCharacters(in: .whitespaces).isEmpty
        HStack(spacing: 4) {
            TextField("Écris ta question", text: $voice.draft, prompt: Text("Écris ta question").foregroundColor(.white.opacity(0.5)))
                .textFieldStyle(.plain).font(.system(size: 14)).tint(VoicePage.tint)
                .focused($focused)
                .onSubmit { voice.submit() }
                .padding(.leading, 14)
            Button { writing ? voice.submit() : voice.trigger() } label: {
                Image(systemName: writing ? "arrow.up" : "mic.fill").font(.system(size: 13, weight: .bold))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 28, height: 28).background(Circle().fill(VoicePage.tint))
            }
            .buttonStyle(PressStyle()).padding(3)
            .accessibilityLabel(writing ? "Envoyer" : "Parler")
        }
        .frame(height: 34)
        .background(Capsule().fill(.white.opacity(focused ? 0.18 : 0.12)))
        .contentShape(Capsule()).onTapGesture { voice.wantsFocus = true }
        .onAppear { take() }
        .onChange(of: voice.wantsFocus) { take() }
    }

    private func take() {
        guard voice.wantsFocus else { return }
        // Au tour suivant : le champ doit d'abord être posé dans la fenêtre.
        DispatchQueue.main.async { voice.onFocus?(); focused = true; voice.wantsFocus = false }
    }
}

/// La phrase lue est en blanc, les autres en retrait, comme des paroles de chanson.
private struct Lines: View {
    @ObservedObject var voice: Voice
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(voice.answer.enumerated()), id: \.offset) { i, s in
                        Text(s).font(.system(size: 16, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                            .opacity(voice.phase == .done || !voice.aloud || voice.speaking == i ? 1 : 0.45)
                            .id(i)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
            .onChange(of: voice.speaking) { _, i in
                guard let i else { return }
                withAnimation(reduce ? nil : .timingCurve(0.77, 0, 0.175, 1, duration: 0.28)) { proxy.scrollTo(i, anchor: .top) }
            }
        }
        .animation(.easeOut(duration: 0.2), value: voice.speaking)
        .animation(.easeOut(duration: 0.2), value: voice.answer.count)
    }
}

private struct LevelBars: View {
    @ObservedObject var meter: Meter
    private let shape: [CGFloat] = [0.35, 0.6, 0.85, 1, 0.85, 0.6, 0.35]
    var body: some View {
        HStack(spacing: 6) {
            ForEach(shape.indices, id: \.self) { i in
                Capsule().fill(VoicePage.tint).frame(width: 6, height: 34)
                    .scaleEffect(y: max(0.18, meter.level * shape[i]))
            }
        }
        .animation(.easeOut(duration: 0.1), value: meter.level)
        .accessibilityHidden(true)
    }
}
