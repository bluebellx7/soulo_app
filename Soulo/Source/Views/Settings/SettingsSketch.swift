import SwiftUI

/// The settings index uses small ink outlines on a single brush mark.
struct SettingsSketch: View {
    enum Motif: String {
        case key = "key", shield = "shield.lefthalf.filled", puzzle = "puzzlepiece.extension"

        var tint: Color {
            switch self {
            case .key: Color(hex: "F4B26E")
            case .shield: Color(hex: "7AAFF6")
            case .puzzle: Color(hex: "B69AEE")
            }
        }
    }
    let motif: Motif

    var body: some View {
        Canvas { context, _ in
            var brush = Path()
            brush.move(to: CGPoint(x: 6, y: 17))
            brush.addCurve(to: CGPoint(x: 24, y: 13), control1: CGPoint(x: 11, y: 16), control2: CGPoint(x: 17, y: 11))
            brush.addLines([CGPoint(x: 27, y: 16), CGPoint(x: 26, y: 18), CGPoint(x: 28, y: 21),
                            CGPoint(x: 24, y: 25), CGPoint(x: 20, y: 24), CGPoint(x: 18, y: 26),
                            CGPoint(x: 10, y: 25), CGPoint(x: 7, y: 22)])
            brush.closeSubpath()
            context.fill(brush, with: .color(motif.tint))
            var ink = Path()
            switch motif {
            case .key:
                ink.move(to: CGPoint(x: 12, y: 6))
                ink.addCurve(to: CGPoint(x: 11, y: 17), control1: CGPoint(x: 5, y: 5), control2: CGPoint(x: 3, y: 16))
                ink.addCurve(to: CGPoint(x: 12, y: 6), control1: CGPoint(x: 18, y: 18), control2: CGPoint(x: 19, y: 7))
                ink.move(to: CGPoint(x: 15, y: 15))
                ink.addLines([CGPoint(x: 15, y: 15), CGPoint(x: 21, y: 21), CGPoint(x: 24, y: 18.5)])
                ink.addLines([CGPoint(x: 21, y: 21), CGPoint(x: 24, y: 24.5), CGPoint(x: 26.5, y: 22)])
            case .shield:
                ink.move(to: CGPoint(x: 16, y: 5))
                ink.addQuadCurve(to: CGPoint(x: 6, y: 8), control: CGPoint(x: 11, y: 7.8))
                ink.addCurve(to: CGPoint(x: 16, y: 26), control1: CGPoint(x: 5.5, y: 17), control2: CGPoint(x: 7, y: 22))
                ink.addCurve(to: CGPoint(x: 26, y: 8), control1: CGPoint(x: 24, y: 23), control2: CGPoint(x: 26, y: 18))
                ink.addQuadCurve(to: CGPoint(x: 16, y: 5), control: CGPoint(x: 22, y: 8))
                ink.move(to: CGPoint(x: 12, y: 16))
                ink.addLines([CGPoint(x: 12, y: 16), CGPoint(x: 15, y: 19), CGPoint(x: 21, y: 13)])
            case .puzzle:
                ink.addLines([CGPoint(x: 6, y: 24), CGPoint(x: 6.5, y: 9), CGPoint(x: 11, y: 9)])
                ink.addCurve(to: CGPoint(x: 18, y: 9), control1: CGPoint(x: 10, y: 3), control2: CGPoint(x: 18, y: 3))
                ink.addLines([CGPoint(x: 18, y: 9), CGPoint(x: 22, y: 9.4), CGPoint(x: 22, y: 13)])
                ink.addCurve(to: CGPoint(x: 22, y: 20), control1: CGPoint(x: 28, y: 12), control2: CGPoint(x: 29, y: 20))
                ink.addLines([CGPoint(x: 22, y: 20), CGPoint(x: 22, y: 25), CGPoint(x: 6, y: 24.5)])
            }
            context.stroke(ink, with: .color(Color(hex: "201F26")),
                           style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 32, height: 32)
        .background(Color(hex: "FBFAF8"), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.black.opacity(0.12), lineWidth: 0.6))
        .accessibilityHidden(true)
    }
}
