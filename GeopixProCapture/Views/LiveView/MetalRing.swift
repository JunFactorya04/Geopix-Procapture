import SwiftUI

/// The look of every ring in the app: a knurled metal cylinder in a black slot, seen from the front. Values
/// are engraved on the band above the ribs, so they turn with it, grow at the needle and fade at the sides.
struct MetalRing: View {
    /// How far the ring is turned, in points at the needle; more brings what stands on the right.
    let roll: Double
    /// Points between two values.
    let pitch: Double
    /// What stands `k` places to the right of the current value; nil draws nothing there.
    var label: ((Int) -> String?)? = nil
    let height: CGFloat

    static let amber = Color(red: 1, green: 0.624, blue: 0.04)
    private static let bright = Color(red: 1, green: 0.70, blue: 0.25)
    private var band: CGFloat { (height * 0.35).rounded() }

    var body: some View {
        ZStack(alignment: .top) {
            Color(white: 0.02)
            LinearGradient(colors: [Color(white: 0.03), Color(white: 0.18)], startPoint: .top, endPoint: .bottom)
                .frame(height: band)
            LinearGradient(stops: Self.metal, startPoint: .top, endPoint: .bottom)
                .padding(.top, band)
            Canvas { ctx, size in
                drawRibs(ctx, size)
                drawLabels(ctx, size)
            }
            // The upper edge of the slot throws a shadow on the ribs.
            LinearGradient(colors: [.black.opacity(0.8), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 9)
                .padding(.top, band)
            LinearGradient(stops: Self.sides, startPoint: .leading, endPoint: .trailing)
            Capsule().fill(Self.amber)
                .frame(width: 3)
                .shadow(color: Self.amber.opacity(0.9), radius: 5)
                .padding(.top, band + 1)
                .padding(.bottom, 3)
        }
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
    }

    private static let metal: [Gradient.Stop] = [
        .init(color: Color(white: 0.02), location: 0), .init(color: Color(white: 0.23), location: 0.10),
        .init(color: Color(white: 0.56), location: 0.30), .init(color: Color(white: 0.80), location: 0.42),
        .init(color: Color(white: 0.47), location: 0.55), .init(color: Color(white: 0.15), location: 0.85),
        .init(color: Color(white: 0.02), location: 1)
    ]

    private static let sides: [Gradient.Stop] = [
        .init(color: .black.opacity(0.95), location: 0), .init(color: .black.opacity(0.22), location: 0.22),
        .init(color: .white.opacity(0.08), location: 0.5), .init(color: .black.opacity(0.22), location: 0.78),
        .init(color: .black.opacity(0.95), location: 1)
    ]

    private func radius(_ size: CGSize) -> Double { max(1, Double(size.width) * 0.56) }

    private func drawRibs(_ ctx: GraphicsContext, _ size: CGSize) {
        let r: Double = radius(size)
        let mid: Double = Double(size.width) / 2
        // About 10 points apart, and a whole number of them to a value: one stands under the needle at rest.
        let perValue: Int = max(1, Int((pitch / 10).rounded()))
        let gap: Double = pitch / Double(perValue)
        let first: Int = Int(((roll - r * 1.5) / gap).rounded(.up))
        let last: Int = Int(((roll + r * 1.5) / gap).rounded(.down))
        guard first <= last else { return }
        let top: Double = Double(band) + 5
        let tall: Double = Double(size.height) - top - 5
        for i in first...last {
            let angle: Double = (Double(i) * gap - roll) / r
            let facing: Double = cos(angle)
            let x: Double = mid + sin(angle) * r
            let w: Double = max(0.6, gap * facing * 0.64)
            let light: Double = 0.35 + 0.65 * facing
            let rect = CGRect(x: x - w / 2, y: top, width: w, height: tall)
            // Lit from the left: a bright edge, the metal, then the groove.
            let shade = Gradient(stops: [
                .init(color: .white.opacity(0.75 * light), location: 0),
                .init(color: Color(white: 0.76).opacity(0.35 * light), location: 0.25),
                .init(color: .black.opacity(0.45), location: 0.7),
                .init(color: .black.opacity(0.95), location: 1)
            ])
            ctx.fill(Path(roundedRect: rect, cornerRadius: min(2, w / 2)),
                     with: .linearGradient(shade, startPoint: CGPoint(x: rect.minX, y: 0), endPoint: CGPoint(x: rect.maxX, y: 0)))
            if i % perValue == 0 {
                let mark = CGRect(x: x - facing, y: Double(band) - 4, width: 2 * facing, height: 5)
                ctx.fill(Path(mark), with: .color(.white.opacity(0.75 * facing)))
            }
        }
    }

    private func drawLabels(_ ctx: GraphicsContext, _ size: CGSize) {
        guard let label else { return }
        let r: Double = radius(size)
        let mid: Double = Double(size.width) / 2
        let dense: Bool = pitch < 40
        let first: Int = Int(((roll - r * 1.25) / pitch).rounded(.up))
        let last: Int = Int(((roll + r * 1.25) / pitch).rounded(.down))
        guard first <= last else { return }
        for k in first...last {
            guard let text = label(k) else { continue }
            let away: Double = Double(k) * pitch - roll
            let angle: Double = away / r
            let facing: Double = cos(angle)
            let near: Double = max(0, 1 - abs(away) / (pitch * 0.7))
            var alpha: Double = 0.85 * facing * facing
            // Close values would touch the large one at the needle.
            if dense && k != 0 { alpha *= min(1, max(0, (abs(away) - 27) / 10)) }
            guard k == 0 || alpha > 0.02 else { continue }
            let ink: Color = k == 0 ? Self.bright : .white.opacity(alpha)
            let drawn = ctx.resolve(Text(text).font(.system(size: 15, weight: k == 0 ? .heavy : .semibold).monospacedDigit()).foregroundColor(ink))
            let wide: Double = Double(drawn.measure(in: CGSize(width: 400, height: 40)).width)
            let zoom: Double = 0.78 + 0.22 * near
            let room: Double = pitch * (dense ? 1.7 : 0.94)
            let fit: Double = min(zoom, room / max(1, wide))
            var place = ctx
            place.translateBy(x: mid + sin(angle) * r * 0.97, y: Double(band) * 0.47)
            place.scaleBy(x: fit * facing, y: fit)
            place.draw(drawn, at: .zero, anchor: .center)
        }
    }
}
