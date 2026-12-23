import AVFoundation
import AppKit
import AudioToolbox
import Speech

/// Niveau du micro, à part pour ne pas redessiner toute la page à chaque mesure.
final class Meter: ObservableObject { @Published var level: CGFloat = 0 }

/// Une question posée à voix haute : écoute, envoi à Claude, réponse écrite et lue en même temps.
final class Voice: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    enum Phase: Equatable { case idle, listening, thinking, answering, done, failed(Problem) }
    enum Problem: Equatable { case microphone, speech, nothingHeard, claude(ClaudeLink.Failure), other(String) }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var heard = ""
    /// La réponse, une phrase par élément.
    @Published private(set) var answer: [String] = []
    @Published private(set) var speaking: Int?
    @Published private(set) var silent = false
    /// Une question écrite reçoit une réponse écrite ; une question parlée est aussi lue.
    @Published private(set) var aloud = true
    @Published var draft = ""
    /// Le champ de texte doit prendre le clavier dès qu'il est visible.
    @Published var wantsFocus = false
    let meter = Meter()

    var onStart: (() -> Void)?
    var onActive: ((Bool) -> Void)?
    var onEnd: (() -> Void)?
    /// Donne le clavier à l'île sans quitter l'app en cours.
    var onFocus: (() -> Void)?
    var isTyping: () -> Bool = { false }
    var isMusicPlaying: () -> Bool = { false }
    var toggleMusic: () -> Void = {}

    var isActive: Bool { [.listening, .thinking, .answering].contains(phase) }

    private let claude = ClaudeLink()
    private let synth = AVSpeechSynthesizer()
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "fr-FR"))
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var committed = ""
    private var pending = ""
    private var received = false
    private var pausedMusic = false
    private var wait: DispatchWorkItem?
    private var index: [ObjectIdentifier: Int] = [:]
    private var session = 0

    /// La meilleure voix française installée : celles de qualité supérieure passent devant.
    private lazy var speaker: AVSpeechSynthesisVoice? = {
        let better = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == "fr-FR" && $0.quality != .default }
        return better.max { $0.quality.rawValue < $1.quality.rawValue } ?? AVSpeechSynthesisVoice(language: "fr-FR")
    }()

    override init() {
        super.init()
        synth.delegate = self
        claude.onText = { [weak self] in self?.receive($0) }
        claude.onDone = { [weak self] in
            guard let self else { return }
            self.flush(all: true); self.received = true; self.finishIfSilent()
        }
        claude.onFailure = { [weak self] in self?.fail(.claude($0)) }
    }

    // MARK: - Écrit

    /// Ouvre le champ de texte, prêt à taper.
    func compose() {
        if isActive { cancel() }
        if case .failed = phase { phase = .idle }
        wantsFocus = true
        onStart?()
    }

    func submit() {
        let q = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !isActive else { return }
        reset()
        draft = ""; heard = q; aloud = false
        wantsFocus = false
        onStart?(); onActive?(true)
        send()
    }

    /// Lit à voix haute une réponse déjà écrite.
    func readAloud() {
        guard phase == .done, !answer.isEmpty else { return }
        aloud = true; silent = Self.isSilent; received = true; index = [:]
        phase = .answering
        onStart?(); onActive?(true)
        for i in answer.indices { speak(i) }
    }

    private func reset() {
        session += 1
        heard = ""; committed = ""; pending = ""; answer = []; speaking = nil; received = false; index = [:]
    }

    private func speak(_ i: Int) {
        let u = AVSpeechUtterance(string: answer[i])
        u.voice = speaker
        u.rate = AVSpeechUtteranceDefaultSpeechRate * 1.04
        index[ObjectIdentifier(u)] = i
        synth.speak(u)
    }

    // MARK: - Commandes

    /// Le même geste démarre, envoie, puis arrête.
    func trigger() {
        switch phase {
        case .idle, .done, .failed: listen()
        case .listening: heard.isEmpty ? cancel() : send()
        case .thinking, .answering: stopAnswer()
        }
    }

    func cancel() {
        switch phase {
        case .listening: closeMic(); settle(.idle)
        case .thinking, .answering: stopAnswer()
        default: break
        }
    }

    private func stopAnswer() {
        claude.ignoreAnswer()
        wait?.cancel()
        // La phase change d'abord : l'arrêt de la voix prévient aussi le délégué.
        let empty = answer.isEmpty
        settle(empty ? .idle : .done)
        synth.stopSpeaking(at: .immediate)
    }

    func quit() { closeMic(); synth.stopSpeaking(at: .immediate); claude.stop() }

    // MARK: - Écoute

    private func listen() {
        reset()
        let s = session
        aloud = true; wantsFocus = false
        phase = .listening
        onStart?(); onActive?(true)
        AVCaptureDevice.requestAccess(for: .audio) { mic in
            guard mic else { DispatchQueue.main.async { if self.session == s { self.fail(.microphone) } }; return }
            SFSpeechRecognizer.requestAuthorization { status in
                DispatchQueue.main.async {
                    guard self.session == s, self.phase == .listening else { return }
                    status == .authorized ? self.openMic() : self.fail(.speech)
                }
            }
        }
    }

    private func openMic() {
        guard let recognizer, recognizer.isAvailable else { return fail(.other("La reconnaissance vocale n’est pas disponible pour l’instant.")) }
        claude.warmUp()
        if isMusicPlaying() { pausedMusic = true; toggleMusic() }
        let engine = AVAudioEngine(), request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        // La voix reste sur le Mac quand il sait la reconnaître seul.
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        let node = engine.inputNode, format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return fail(.other("Aucun micro n’est branché.")) }
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] b, _ in
            request.append(b)
            guard let c = b.floatChannelData?[0], b.frameLength > 0 else { return }
            var sum: Float = 0
            for i in 0..<Int(b.frameLength) { sum += c[i] * c[i] }
            let db = 10 * log10(sum / Float(b.frameLength) + 1e-9)
            let level = CGFloat(min(1, max(0, (db + 55) / 40)))
            DispatchQueue.main.async { if let m = self?.meter { m.level = max(level, m.level * 0.8) } }
        }
        do { try engine.start() } catch { node.removeTap(onBus: 0); return fail(.other("Le micro n’a pas démarré.")) }
        self.engine = engine; self.request = request
        let s = session
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, self.session == s, self.phase == .listening else { return }
                if let result {
                    let text = result.bestTranscription.formattedString
                    let full = [self.committed, text].filter { !$0.isEmpty }.joined(separator: " ")
                    // Après une pause, macOS repart parfois d'un texte vide : on garde ce qui était compris.
                    if result.speechRecognitionMetadata != nil, !text.isEmpty { self.committed = full }
                    if !full.isEmpty, full != self.heard { self.heard = full; self.silence(after: 1.6) }
                } else if error != nil {
                    self.heard.isEmpty ? self.fail(.nothingHeard) : self.send()
                }
            }
        }
        silence(after: 8)
    }

    /// Un silence termine la question.
    private func silence(after s: Double) {
        later(s) { [weak self] in
            guard let self, self.phase == .listening else { return }
            self.heard.isEmpty ? self.fail(.nothingHeard) : self.send()
        }
    }

    private func closeMic() {
        wait?.cancel()
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop(); engine = nil
        request?.endAudio(); request = nil
        task?.cancel(); task = nil
        meter.level = 0
    }

    // MARK: - Réponse

    private func send() {
        closeMic()
        phase = .thinking
        silent = aloud && Self.isSilent
        later(60) { [weak self] in if self?.phase == .thinking { self?.fail(.other("Claude met trop de temps à répondre.")) } }
        claude.ask(heard)
    }

    #if DEBUG
    /// Pose une question écrite, pour vérifier la réponse sans micro.
    func test(_ q: String) { session += 1; heard = q; answer = []; speaking = nil; received = false; pending = ""; index = [:]; onStart?(); send() }
    func show(_ p: Phase, heard h: String) { heard = h; phase = p }
    #endif

    private func receive(_ t: String) {
        guard phase == .thinking || phase == .answering else { return }
        pending += t
        flush(all: false)
    }

    /// Chaque phrase complète s'affiche et part à la voix sans attendre la suite.
    private func flush(all: Bool) {
        let parts = Self.sentences(&pending, all: all)
        guard !parts.isEmpty else { return }
        wait?.cancel()
        if phase == .thinking { phase = .answering }
        for p in parts {
            answer.append(p)
            if aloud { speak(answer.count - 1) }
        }
    }

    static func sentences(_ text: inout String, all: Bool) -> [String] {
        var out: [String] = [], current = ""
        let chars = Array(text)
        var kept = 0
        for (i, c) in chars.enumerated() {
            current.append(c)
            let next = i + 1 < chars.count ? chars[i + 1] : nil
            let ends = c == "\n" || (".!?…".contains(c) && next?.isWhitespace == true && current.trimmingCharacters(in: .whitespaces).count > 3)
            if ends { out.append(current); current = ""; kept = i + 1 }
        }
        if all { out.append(current); kept = chars.count }
        text = String(chars[kept...])
        return out.map { $0.filter { !"*#`".contains($0) }.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private func finishIfSilent() {
        guard received, phase == .answering || phase == .thinking, !synth.isSpeaking else { return }
        answer.isEmpty ? fail(.other("Claude n’a rien répondu.")) : settle(.done)
    }

    private func fail(_ p: Problem) {
        closeMic()
        claude.ignoreAnswer()
        settle(.failed(p))
        synth.stopSpeaking(at: .immediate)
    }

    private func settle(_ p: Phase) {
        wait?.cancel()
        // Le champ reprend la saisie pour enchaîner, sauf si on est parti dans une autre app entre-temps.
        wantsFocus = p == .done && !aloud && isTyping()
        phase = p; speaking = nil
        if pausedMusic { pausedMusic = false; if !isMusicPlaying() { toggleMusic() } }
        claude.rest()
        onActive?(false); onEnd?()
    }

    private func later(_ s: Double, _ work: @escaping () -> Void) {
        wait?.cancel()
        let w = DispatchWorkItem(block: work)
        wait = w
        DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: w)
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) {
        let id = ObjectIdentifier(u)
        DispatchQueue.main.async { if self.phase == .answering, let i = self.index[id] { self.speaking = i } }
    }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        DispatchQueue.main.async { self.finishIfSilent() }
    }

    /// Volume à zéro ou son coupé : on le signale, sinon la voix semblerait en panne.
    private static var isSilent: Bool {
        guard let d = AudioObjectID.defaultOutput else { return true }
        let muted = (d.read(kAudioDevicePropertyMute, default: UInt32(0), scope: kAudioObjectPropertyScopeOutput) ?? 0) != 0
        return muted || d.read(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, default: Float(1), scope: kAudioObjectPropertyScopeOutput) == 0
    }
}
