import AppKit
import CoreImage
import SwiftUI

struct Track: Equatable {
    var title = "", artist = ""
    var duration = 0.0, position = 0.0
    var stamp = Date()
    var playing = false
    func elapsed(at date: Date = Date()) -> Double {
        min(duration, max(0, position + (playing ? date.timeIntervalSince(stamp) : 0)))
    }
}

/// Lecture en cours de tout le Mac : Deezer, Spotify, Apple Music, navigateur…
/// macOS réserve cette information à ses propres outils : on passe donc par `osascript`, qui y a droit.
/// Ce n'est pas une API publique, une mise à jour de macOS peut la casser.
final class NowPlaying: ObservableObject {
    @Published private(set) var track: Track?
    @Published private(set) var artwork: NSImage?
    @Published private(set) var accent = Color.white
    @Published private(set) var source = ""
    private var pausedAt: Date?
    private var artKey = ""
    private var helper: Process?
    private var pending = Data()
    private var stopped = false
    private let artFile = FileManager.default.temporaryDirectory.appendingPathComponent("island-artwork")

    /// Comme sur iPhone, l'activité disparaît peu après la mise en pause.
    var isLive: Bool {
        guard let track else { return false }
        return track.playing || Date().timeIntervalSince(pausedAt ?? .distantPast) < 10
    }

    private struct Info: Decodable {
        var id: String?, title: String?, artist: String?, art: String?
        var duration: Double?, elapsed: Double?, stamp: Double?
        var playing: Bool?
    }

    private static let framework = """
    ObjC.import('Foundation'); ObjC.import('unistd');
    $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework/').load;
    """

    /// Écrit une ligne JSON à chaque changement. S'arrête avec l'app, et se renouvelle toutes les heures.
    private var watcher: String { Self.framework + """
    function run(argv) {
      const R = $.NSClassFromString('MRNowPlayingRequest'), out = $.NSFileHandle.fileHandleWithStandardOutput;
      const parent = $.getppid(), P = 'kMRMediaRemoteNowPlayingInfo';
      let last = '';
      for (let n = 0; n < 3600 && $.getppid() === parent; n++) {
        const o = {};
        try {
          const path = R.localNowPlayingPlayerPath, item = R.localNowPlayingItem, d = item.nowPlayingInfo;
          const get = k => { const v = d.objectForKey(P + k); return v.isNil() ? null : v; };
          const num = k => { const v = get(k); return v ? Number(v.doubleValue) : 0; };
          const str = k => { const v = get(k); return v ? '' + ObjC.unwrap(v.description) : ''; };
          const c = path.client, up = c.parentApplicationBundleIdentifier;
          o.id = '' + ObjC.unwrap(up.isNil() ? c.bundleIdentifier : up);
          o.title = str('Title'); o.artist = str('Artist');
          o.duration = num('Duration'); o.elapsed = num('ElapsedTime');
          const t = get('Timestamp'); o.stamp = t ? Number(t.timeIntervalSince1970) : 0;
          o.playing = !!R.localIsPlaying;
          o.art = o.title + '|' + o.artist + '|' + str('ArtworkIdentifier');
        } catch (e) {}
        const line = JSON.stringify(o);
        if (line !== last) { last = line; out.writeData($(line + '\\n').dataUsingEncoding($.NSUTF8StringEncoding)); }
        delay(1);
      }
    }
    """ }

    func start() {
        guard !stopped else { return }
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-l", "JavaScript", "-e", watcher]
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.receive(d) }
        }
        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self?.pending = Data(); self?.start() }
        }
        guard (try? p.run()) != nil else { return }
        helper = p
    }

    func stop() { stopped = true; helper?.terminate() }

    private func receive(_ data: Data) {
        pending.append(data)
        while let end = pending.firstIndex(of: 10) {
            let line = pending[pending.startIndex..<end]
            pending = Data(pending[pending.index(after: end)...])
            if let info = try? JSONDecoder().decode(Info.self, from: line) { apply(info) }
        }
    }

    private func apply(_ i: Info) {
        guard let title = i.title, !title.isEmpty else { track = nil; pausedAt = nil; return }
        var t = Track(title: title, artist: i.artist ?? "")
        t.duration = i.duration ?? 0
        t.position = i.elapsed ?? 0
        t.playing = i.playing ?? false
        if let s = i.stamp, s > 0, t.playing { t.stamp = Date(timeIntervalSince1970: s) }
        pausedAt = t.playing ? nil : (pausedAt ?? (track == nil ? .distantPast : Date()))
        track = t
        if !t.playing { DispatchQueue.main.asyncAfter(deadline: .now() + 10.1) { self.objectWillChange.send() } }
        source = i.id.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first?.localizedName } ?? ""
        let key = i.art ?? ""
        if key != artKey {
            artKey = key
            loadArtwork(key, retry: true)
        }
    }

    private func loadArtwork(_ key: String, retry: Bool) {
        guard let lib = Bundle.main.privateFrameworksURL?.appendingPathComponent("artwork.dylib") else { return }
        try? FileManager.default.removeItem(at: artFile)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = ["-e", "use DynaLoader; my $l = DynaLoader::dl_load_file($ARGV[0], 0) or exit 1; my $s = DynaLoader::dl_find_symbol($l, 'island_artwork') or exit 1; my $f = DynaLoader::dl_install_xsub('main::go', $s); &$f();", lib.path]
        p.environment = ["ISLAND_ART": artFile.path]
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, key == self.artKey else { return }
                let image = (try? Data(contentsOf: self.artFile)).flatMap(NSImage.init(data:))
                self.setArtwork(image, key)
                // Un site web fournit parfois sa pochette un peu après le titre.
                if image == nil, retry {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if key == self.artKey { self.loadArtwork(key, retry: false) } }
                }
            }
        }
        try? p.run()
    }

    func toggle() {
        if var t = track {
            // Réponse immédiate ; le lecteur confirmera.
            t.position = t.elapsed(); t.stamp = Date(); t.playing.toggle()
            pausedAt = t.playing ? nil : Date()
            track = t
        }
        send("$.MRMediaRemoteSendCommand(2, $())")
    }
    func next() { send("$.MRMediaRemoteSendCommand(4, $())") }
    func previous() { send("$.MRMediaRemoteSendCommand(5, $())") }
    func seek(_ seconds: Double) {
        track?.position = seconds
        track?.stamp = Date()
        send("$.MRMediaRemoteSetElapsedTime(\(Int(seconds)))")
    }

    private func send(_ call: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-l", "JavaScript", "-e", Self.framework + """
        ObjC.bindFunction('MRMediaRemoteSendCommand', ['bool', ['int', 'id']]);
        ObjC.bindFunction('MRMediaRemoteSetElapsedTime', ['void', ['double']]);
        \(call); delay(0.2);
        """]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }

    private func setArtwork(_ image: NSImage?, _ key: String) {
        guard key == artKey else { return }
        artwork = image
        accent = image.flatMap(Self.averageColor) ?? .white
    }

    /// Couleur dominante de la pochette, éclaircie pour rester lisible sur le noir.
    static func averageColor(_ image: NSImage) -> Color? {
        guard let tiff = image.tiffRepresentation, let ci = CIImage(data: tiff),
              let out = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: ci, kCIInputExtentKey: CIVector(cgRect: ci.extent)])?.outputImage
        else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        CIContext().render(out, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        let c = NSColor(srgbRed: CGFloat(px[0]) / 255, green: CGFloat(px[1]) / 255, blue: CGFloat(px[2]) / 255, alpha: 1)
        return Color(hue: c.hueComponent, saturation: min(0.75, c.saturationComponent * 1.4), brightness: max(0.85, c.brightnessComponent))
    }
}
