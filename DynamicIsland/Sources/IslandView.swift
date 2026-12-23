import SwiftUI

/// Noir plein, coins supérieurs concaves qui fondent dans le bord de l'écran.
struct IslandShape: Shape {
    var top: CGFloat, bottom: CGFloat
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(top, bottom) }
        set { top = newValue.first; bottom = newValue.second }
    }
    func path(in r: CGRect) -> Path {
        var p = Path()
        let t = max(0, top), b = max(0, min(bottom, r.height - t))
        p.move(to: CGPoint(x: r.minX - t, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.minY + t), control: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY - b))
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX + b, y: r.maxY), radius: b)
        p.addLine(to: CGPoint(x: r.maxX - b, y: r.maxY))
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.maxX, y: r.maxY - b), radius: b)
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + t))
        p.addQuadCurve(to: CGPoint(x: r.maxX + t, y: r.minY), control: CGPoint(x: r.maxX, y: r.minY))
        p.closeSubpath()
        return p
    }
}

/// Entrée et sortie : jamais depuis zéro, avec un léger flou pour fondre les deux états.
struct Morph: ViewModifier {
    let hidden: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce
    func body(content: Content) -> some View {
        content
            .scaleEffect(hidden && !reduce ? 0.95 : 1, anchor: .top)
            .blur(radius: hidden && !reduce ? 4 : 0)
            .opacity(hidden ? 0 : 1)
    }
}
extension AnyTransition {
    static var morph: AnyTransition { .modifier(active: Morph(hidden: true), identity: Morph(hidden: false)) }
}

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(Motion.press, value: configuration.isPressed)
    }
}

struct IslandView: View {
    @ObservedObject var model: IslandModel
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        let size = model.size
        ZStack(alignment: .top) {
            if model.hasBubble {
                Bubble(model: model, activity: model.activities[1])
                    .frame(width: model.notch.height - 4, height: model.notch.height - 4)
                    .background(Circle().fill(.black))
                    .offset(x: size.width / 2 + model.notch.height / 2 + 8, y: 2)
                    .transition(reduce ? .opacity : .modifier(
                        active: BubbleSplit(progress: 0), identity: BubbleSplit(progress: 1)))
            }
            ZStack(alignment: .top) {
                IslandShape(top: model.expanded ? 12 : 6, bottom: model.expanded ? 34 : (model.hovering ? 14 : 11))
                    .fill(.black)
                    .shadow(color: .black.opacity(model.expanded ? 0.45 : (model.hovering ? 0.3 : 0)),
                            radius: model.expanded ? 18 : 8, y: model.expanded ? 8 : 3)
                if model.expanded, OpeningGlow.enabled {
                    OpeningGlow(tint: model.glowTint).transition(.opacity)
                }
                content
            }
            .frame(width: size.width, height: size.height, alignment: .top)
        }
        .frame(width: IslandModel.panelSize.width, height: IslandModel.panelSize.height, alignment: .top)
        .animation(reduce ? .easeOut(duration: 0.2) : nil, value: model.expanded)
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
    }

    @ViewBuilder private var content: some View {
        if model.expanded {
            ExpandedView(model: model)
                .frame(width: IslandModel.openSize.width, height: IslandModel.openSize.height)
                .transition(.morph)
        } else if let alert = model.alert {
            AlertView(alert: alert, notch: model.notch, ear: model.earWidth)
                .id(alert.id)
                .transition(.morph)
        } else if let first = model.activities.first {
            CompactView(model: model, activity: first)
                .transition(.morph)
        }
    }
}

/// La bulle se détache de l'île au lieu d'apparaître de nulle part.
struct BubbleSplit: ViewModifier {
    let progress: CGFloat
    func body(content: Content) -> some View {
        content.scaleEffect(0.9 + 0.1 * progress).offset(x: -36 * (1 - progress)).opacity(progress)
    }
}

struct AlertView: View {
    let alert: IslandAlert
    let notch: CGSize
    let ear: CGFloat
    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: alert.symbol).foregroundStyle(alert.tint)
                Text(alert.title).lineLimit(1).minimumScaleFactor(0.8)
            }
            .padding(.leading, 14)
            .frame(width: ear, alignment: .leading)
            Spacer(minLength: 0)
            Text(alert.value).foregroundStyle(alert.tint).monospacedDigit()
                .padding(.trailing, 14)
                .frame(width: ear, alignment: .trailing)
        }
        .font(.system(size: 12, weight: .semibold))
        .frame(height: notch.height)
        .accessibilityElement(children: .combine)
    }
}

struct CompactView: View {
    @ObservedObject var model: IslandModel
    let activity: Activity
    var body: some View {
        HStack(spacing: 0) {
            leading.frame(width: model.earWidth)
            Spacer(minLength: 0)
            trailing.frame(width: model.earWidth)
        }
        .frame(height: model.notch.height)
    }

    @ViewBuilder private var leading: some View {
        switch activity {
        case .music: Artwork(image: model.music.artwork, size: 22, radius: 6)
        case .timer: TimerRing(countdown: model.countdown, size: 18, line: 2.5)
        case .mic: Image(systemName: "mic.fill").font(.system(size: 13)).foregroundStyle(.orange)
        case .camera: Image(systemName: "video.fill").font(.system(size: 12)).foregroundStyle(.green)
        }
    }

    @ViewBuilder private var trailing: some View {
        switch activity {
        case .music: Waveform(playing: model.music.track?.playing == true, tint: model.music.accent).frame(width: 18, height: 14)
        case .timer: TimerText(countdown: model.countdown).font(.system(size: 13, weight: .semibold)).foregroundStyle(.orange)
        case .mic: Circle().fill(.orange).frame(width: 7, height: 7)
        case .camera: Circle().fill(.green).frame(width: 7, height: 7)
        }
    }
}

struct Bubble: View {
    @ObservedObject var model: IslandModel
    let activity: Activity
    var body: some View {
        switch activity {
        case .timer: TimerRing(countdown: model.countdown, size: 17, line: 2.5)
        case .mic: Image(systemName: "mic.fill").font(.system(size: 12)).foregroundStyle(.orange)
        case .camera: Image(systemName: "video.fill").font(.system(size: 11)).foregroundStyle(.green)
        case .music: Artwork(image: model.music.artwork, size: 20, radius: 10)
        }
    }
}

struct Artwork: View {
    let image: NSImage?
    let size: CGFloat, radius: CGFloat
    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Color.white.opacity(0.12)
                Image(systemName: "music.note").font(.system(size: size * 0.42)).foregroundStyle(.white.opacity(0.6))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

struct Waveform: View {
    let playing: Bool
    let tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !playing || reduce)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            Canvas { g, size in
                let n = 5, w = size.width / CGFloat(n * 2 - 1)
                for i in 0..<n {
                    let x = Double(i)
                    let wave = abs(sin(t * (3.1 + x * 0.7) + x * 1.9) * 0.6 + sin(t * (5.3 - x * 0.4) + x) * 0.4)
                    let h = playing ? max(w, size.height * (0.25 + 0.75 * wave)) : w
                    let r = CGRect(x: CGFloat(i * 2) * w, y: (size.height - h) / 2, width: w, height: h)
                    g.fill(Path(roundedRect: r, cornerRadius: w / 2), with: .color(tint))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

struct TimerRing: View {
    @ObservedObject var countdown: Countdown
    let size: CGFloat, line: CGFloat
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            ZStack {
                Circle().stroke(.orange.opacity(0.25), lineWidth: line)
                Circle().trim(from: 0, to: countdown.total > 0 ? countdown.left(at: ctx.date) / countdown.total : 0)
                    .stroke(.orange, style: .init(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
        .frame(width: size, height: size)
    }
}

struct TimerText: View {
    @ObservedObject var countdown: Countdown
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
            Text(clock(countdown.left(at: ctx.date).rounded(.up))).monospacedDigit()
        }
    }
}

func clock(_ s: Double) -> String {
    let n = Int(max(0, s))
    return n >= 3600 ? String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60) : String(format: "%d:%02d", n / 60, n % 60)
}
