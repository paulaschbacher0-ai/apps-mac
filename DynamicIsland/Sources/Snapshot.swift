#if DEBUG
import SwiftUI

/// Compilé avec -D DEBUG : `DynamicIsland --snapshot <dossier>` enregistre chaque état en PNG.
enum Snapshot {
    @MainActor static func runIfAsked(_ model: IslandModel) {
        let args = CommandLine.arguments
        // `--voix <dossier>` déroule un échange avec Claude sans micro.
        if let i = args.firstIndex(of: "--voix"), args.count > i + 1 { return voice(model, URL(fileURLWithPath: args[i + 1])) }
        // `--effet <dossier>` : dessine la lumière d'ouverture hors écran, étape par étape.
        if let i = args.firstIndex(of: "--effet"), args.count > i + 1 {
            for (n, p) in [0.1, 0.25, 0.4, 0.55, 0.65, 0.8, 0.9, 1].enumerated() {
                let r = ImageRenderer(content: OpeningGlow.frame(p, tint: n % 2 == 0 ? .cyan : .orange))
                if let t = r.nsImage?.tiffRepresentation { try? NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[i + 1] + "/\(n + 1).png")) }
            }
            exit(0)
        }
        if let i = args.firstIndex(of: "--ecrit"), args.count > i + 1 { return typed(model, URL(fileURLWithPath: args[i + 1])) }
        guard let i = args.firstIndex(of: "--snapshot"), args.count > i + 1 else { return }
        let dir = URL(fileURLWithPath: args[i + 1])
        let steps: [(String, () -> Void)] = [
            ("1-repos", {}),
            ("2-minuteur", { model.countdown.start(272) }),
            ("3-alerte", { model.show(.init(symbol: "bolt.fill", title: "En charge", value: "82 %", tint: .green), for: 1.2) }),
            ("4-page-minuteur", { model.open(.timer) }),
            ("5-page-musique", { model.go(.music) }),
            ("6-page-son", { model.go(.sound) }),
            ("6b-etagere", { model.shelf.add([URL(fileURLWithPath: "/System/Applications/Notes.app"), URL(fileURLWithPath: "/etc/hosts")]); model.go(.shelf) }),
            ("7-page-etat", { model.go(.status) }),
            ("7b-appareils", { model.devices.simulate() }),
            ("8-minuteurs", { model.countdown.cancel(); model.go(.timer) }),
        ]
        for (n, step) in steps.enumerated() {
            let t = 4 + Double(n) * 2
            DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: step.1)
            DispatchQueue.main.asyncAfter(deadline: .now() + t + 1) { save(dir.appendingPathComponent(step.0 + ".png")) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4 + Double(steps.count) * 2) { NSApp.terminate(nil) }
    }

    /// `--ecrit <dossier>` : tape une question dans le champ, l'envoie, puis ferme avec Échap.
    private static func typed(_ model: IslandModel, _ dir: URL) {
        let panel = NSApp.windows.first { $0 is IslandPanel }!
        func key(_ c: String, _ code: UInt16) {
            for t in [NSEvent.EventType.keyDown, .keyUp] {
                panel.sendEvent(NSEvent.keyEvent(with: t, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                                                 context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code)!)
            }
        }
        func say(_ s: String) { print(s, "clavier=\(panel.isKeyWindow) ouvert=\(model.expanded) phase=\(model.voice.phase) brouillon='\(model.voice.draft)' phrases=\(model.voice.answer.count) lue=\(model.voice.speaking != nil) devant=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "") veut=\(model.voice.wantsFocus)"); fflush(stdout) }
        let steps: [(Double, () -> Void)] = [
            (1, { model.voice.compose() }),
            (2, { say("ouvert"); save(dir.appendingPathComponent("e1.png")); for c in "Capitale du Japon ?" { key(String(c), 0) } }),
            (2.6, { say("tapé"); save(dir.appendingPathComponent("e2.png")); key("\r", 36) }),
            (2.8, { say("envoyé") }),
            (12, { say("répondu"); save(dir.appendingPathComponent("e3.png")); for c in "Et son plat typique ?" { key(String(c), 0) }; key("\r", 36) }),
            (21, { say("suite"); save(dir.appendingPathComponent("e4.png")); model.voice.readAloud() }),
            (22, { say("lecture"); model.voice.cancel() }),
            (23, { say("lecture arrêtée"); model.voice.compose() }),
            (24, { say("avant échap"); key("\u{1b}", 53) }),
            (25, { say("après échap"); model.voice.compose() }),
            (25.5, { say("rouvert"); model.go(.music) }),
            (26, { say("autre page"); NSApp.terminate(nil) }),
        ]
        for (t, s) in steps { DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: s) }
    }

    private static func voice(_ model: IslandModel, _ dir: URL) {
        var last = "", start = Date()
        Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
            let now = "\(model.voice.phase) phrase=\(model.voice.speaking.map(String.init) ?? "-") écrites=\(model.voice.answer.count) ouvert=\(model.expanded)"
            if now != last { last = now; print(String(format: "%5.2f", Date().timeIntervalSince(start)), now); fflush(stdout) }
        }
        let steps: [(Double, String?, () -> Void)] = [
            (2, "v1-repos", { model.voice.onStart?() }),
            (4, "v2-ecoute", { model.voice.show(.listening, heard: "Quelle est la hauteur de la tour Eiffel") }),
            (6, "v3-reflexion", { start = Date(); model.voice.test("Quelle est la hauteur de la tour Eiffel ?") }),
            (9, "v4-reponse", {}),
            (21, "v5-fin", {}),
            (23, nil, { model.voice.test("Et une deuxième ?") }),
            (36, nil, { NSApp.terminate(nil) }),
        ]
        for (t, name, step) in steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: step)
            if let name { DispatchQueue.main.asyncAfter(deadline: .now() + t + 0.8) { save(dir.appendingPathComponent(name + ".png")) } }
        }
    }

    private static func save(_ url: URL) {
        guard let view = NSApp.windows.first(where: { $0 is IslandPanel })?.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        // Fond bleu, sinon le noir de l'île serait invisible.
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size, flipped: false) { r in
            NSColor.systemBlue.setFill(); r.fill(); return rep.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        }
        if let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? png.write(to: url)
        }
    }
}
#endif
