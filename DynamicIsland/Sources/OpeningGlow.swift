import SwiftUI

/// Bord de l'île, de l'encoche au milieu du bas. L'autre moitié est son reflet.
private struct HalfRim: Shape {
    var top: CGFloat, bottom: CGFloat
    func path(in r: CGRect) -> Path {
        var p = Path()
        let b = min(bottom, r.height - top)
        p.move(to: CGPoint(x: r.minX - top, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.minY + top), control: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY - b))
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX + b, y: r.maxY), radius: b)
        p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
        return p
    }
}

/// La lumière glisse le long du bord, se rejoint en bas et s'éteint.
/// Purement décoratif : l'île est utilisable dès la première image.
private struct Sweep: View, Animatable {
    var progress: Double
    let tint: Color
    let still: Bool
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        // La tête arrive en bas aux deux tiers, la traîne la rattrape, puis tout s'éteint.
        let head = still ? 1 : min(1, progress / 0.65)
        let tail = still ? 0 : max(0, (progress - 0.3) / 0.7) * 0.8
        let fade = progress < 0.55 ? min(1, progress / 0.08) : max(0, (1 - progress) / 0.45)
        ZStack {
            side(tail, head)
            side(tail, head).scaleEffect(x: -1)
        }
        .opacity(fade)
    }

    private func side(_ from: Double, _ to: Double) -> some View {
        let rim = HalfRim(top: 12, bottom: 34).trim(from: from, to: to)
        return ZStack {
            rim.stroke(tint, style: .init(lineWidth: 9, lineCap: .round)).blur(radius: 12)
            rim.stroke(tint, style: .init(lineWidth: 3, lineCap: .round)).blur(radius: 2)
            rim.stroke(.white.opacity(0.85), style: .init(lineWidth: 1.2, lineCap: .round))
        }
    }
}

struct OpeningGlow: View {
    static let key = "effetOuverture"
    static var enabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    let tint: Color
    @Local private var progress = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        Sweep(progress: progress, tint: tint, still: reduce)
            .allowsHitTesting(false).accessibilityHidden(true)
            .onAppear { withAnimation(.timingCurve(0.3, 0.6, 0.4, 1, duration: 0.75)) { progress = 1 } }
    }

    #if DEBUG
    static func frame(_ p: Double, tint: Color) -> some View {
        ZStack {
            IslandShape(top: 12, bottom: 34).fill(.black)
            Sweep(progress: p, tint: tint, still: false)
        }
        .frame(width: 580, height: 232).frame(width: 660, height: 270, alignment: .top).background(Color(white: 0.25))
    }
    #endif
}
