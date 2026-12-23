import Foundation

/// Parle à Claude Sonnet par la commande `claude` déjà installée sur le Mac, avec le compte de l'utilisateur.
/// Aucun mot de passe ni clé ne passe par l'app.
final class ClaudeLink {
    enum Failure: Equatable { case missing, signedOut, other(String) }
    var onText: ((String) -> Void)?
    var onDone: (() -> Void)?
    var onFailure: ((Failure) -> Void)?

    private var process: Process?
    private var input: FileHandle?
    private var buffer = Data()
    private var sent = 0, finished = 0
    /// Question dont on attend la réponse ; les réponses interrompues continuent en silence.
    private var wanted = 0
    private var idle: DispatchWorkItem?

    static var binary: URL? {
        #if DEBUG
        if let p = ProcessInfo.processInfo.environment["ILE_CLAUDE"] { return URL(fileURLWithPath: p) }
        #endif
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [home + "/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            .first(where: FileManager.default.isExecutableFile).map { URL(fileURLWithPath: $0) }
    }

    private static let prompt = """
    Tu réponds à une question posée à voix haute sur un Mac. Ta réponse est lue par une voix de synthèse et affichée dans un petit encart.
    Réponds dans la langue de la question, en une à quatre phrases courtes, sauf si on te demande des détails.
    Écris du texte simple qui se lit bien à l'oral : pas de Markdown, de liste, d'emoji, ni d'adresse web.
    La question vient d'une dictée : si un mot semble mal reconnu, comprends l'intention.
    Cherche sur le web quand la réponse dépend de l'actualité.
    """

    /// Lancé dès l'écoute, pour que Claude soit prêt quand la question est finie.
    func warmUp() {
        idle?.cancel()
        guard process?.isRunning != true, let binary = Self.binary else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ile-claude")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let p = Process(), stdin = Pipe(), stdout = Pipe()
        p.executableURL = binary
        p.currentDirectoryURL = folder
        p.arguments = ["-p", "--model", "claude-sonnet-5-6", "--effort", "low",
                       "--safe-mode", "--strict-mcp-config", "--disable-slash-commands", "--no-session-persistence",
                       // La recherche web est le seul outil : ni fichiers, ni commandes.
                       "--tools", "WebSearch", "--allowedTools", "WebSearch",
                       "--input-format", "stream-json", "--output-format", "stream-json", "--include-partial-messages", "--verbose",
                       "--system-prompt", Self.prompt + "\nNous sommes le \(Date().formatted(date: .complete, time: .shortened))."]
        let e = ProcessInfo.processInfo.environment
        p.environment = ["HOME": NSHomeDirectory(), "USER": NSUserName(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "fr_FR.UTF-8",
                         "TMPDIR": e["TMPDIR"] ?? NSTemporaryDirectory()]
        p.standardInput = stdin; p.standardOutput = stdout; p.standardError = FileHandle.nullDevice
        buffer = Data(); sent = 0; finished = 0; wanted = 0
        stdout.fileHandleForReading.readabilityHandler = { [weak self, weak p] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            DispatchQueue.main.async { if let self, self.process === p { self.receive(d) } }
        }
        p.terminationHandler = { [weak self] p in
            DispatchQueue.main.async {
                guard let self, self.process === p else { return }
                self.process = nil; self.input = nil
                if self.wanted > self.finished { self.fail(.other("Claude s’est arrêté avant de répondre.")) }
            }
        }
        do { try p.run() } catch { return }
        process = p; input = stdin.fileHandleForWriting
    }

    func ask(_ question: String) {
        guard Self.binary != nil else { onFailure?(.missing); return }
        warmUp()
        let message: [String: Any] = ["type": "user", "message": ["role": "user", "content": question]]
        guard let input, var line = try? JSONSerialization.data(withJSONObject: message) else { fail(.other("Impossible de lancer Claude.")); return }
        line.append(10)
        sent += 1; wanted = sent
        do { try input.write(contentsOf: line) } catch { fail(.other("Claude ne répond pas.")) }
    }

    /// On cesse d'écouter la réponse, sans perdre le fil de la conversation.
    func ignoreAnswer() { wanted = 0 }

    /// Garde le contexte quelques minutes pour les questions qui s'enchaînent, puis libère la mémoire.
    func rest() {
        idle?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.stop() }
        idle = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 300, execute: w)
    }

    func stop() {
        idle?.cancel()
        let p = process
        process = nil; input = nil; wanted = 0
        p?.terminate()
    }

    private func fail(_ f: Failure) { stop(); onFailure?(f) }

    private func receive(_ d: Data) {
        buffer.append(d)
        while let end = buffer.firstIndex(of: 10) {
            let line = buffer[buffer.startIndex..<end]
            buffer = Data(buffer[buffer.index(after: end)...])
            guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let type = o["type"] as? String else { continue }
            let mine = wanted > 0 && finished + 1 == wanted
            if type == "stream_event", mine, let e = o["event"] as? [String: Any], e["type"] as? String == "content_block_delta",
               let delta = e["delta"] as? [String: Any], delta["type"] as? String == "text_delta", let t = delta["text"] as? String {
                onText?(t)
            } else if type == "stream_event", mine, let e = o["event"] as? [String: Any], e["type"] as? String == "content_block_stop" {
                // Deux blocs de texte (avant et après une recherche) ne doivent pas se coller.
                onText?("\n")
            } else if type == "result" {
                finished += 1
                guard mine else { continue }
                if o["is_error"] as? Bool == true {
                    let text = o["result"] as? String ?? ""
                    let auth = ["authenticate", "/login", "logged in", "log in", "api key", "401"].contains { text.localizedCaseInsensitiveContains($0) }
                    fail(auth ? .signedOut : .other(text.isEmpty ? "Claude n’a pas pu répondre." : String(text.prefix(160))))
                    return
                }
                wanted = 0
                onDone?()
            }
        }
    }
}
