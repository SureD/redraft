import SwiftUI

struct DraftAssistantMark: View {
  static var buttonIcon: some View {
    DraftAssistantMark().frame(width: 18, height: 18)
  }

  var body: some View {
    ZStack(alignment: .topTrailing) {
      Spark(hasEyes: true)
        .fill(PaperTheme.inspiration.gradient, style: FillStyle(eoFill: true))
      Spark(hasEyes: false)
        .fill(PaperTheme.inspiration)
        .scaleEffect(0.3, anchor: .topTrailing)
    }
    .aspectRatio(1, contentMode: .fit)
    .accessibilityHidden(true)
  }

  private struct Spark: Shape {
    let hasEyes: Bool

    func path(in rect: CGRect) -> Path {
      // Draw one rounded point and its shoulder four times on a 100-unit square.
      var path = Path()
      path.move(to: CGPoint(x: -8, y: -44))
      for index in 0..<4 {
        let rotation = CGAffineTransform(rotationAngle: CGFloat(index) * .pi / 2)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
          CGPoint(x: x, y: y).applying(rotation)
        }
        path.addCurve(to: point(8, -44), control1: point(-6, -52), control2: point(6, -52))
        path.addCurve(to: point(44, -8), control1: point(13, -23), control2: point(23, -13))
      }
      path.closeSubpath()

      // Cut the eyes out so they follow the toolbar material and selection background.
      if hasEyes {
        for x: CGFloat in [-16, 6] {
          path.addRoundedRect(
            in: CGRect(x: x, y: -10, width: 10, height: 20),
            cornerSize: CGSize(width: 5, height: 5))
        }
      }
      let scale = min(rect.width, rect.height) / 100
      return path.applying(
        CGAffineTransform(translationX: rect.midX, y: rect.midY).scaledBy(x: scale, y: scale))
    }
  }
}
