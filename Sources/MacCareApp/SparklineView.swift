import SwiftUI

struct SparklineView: View {
    let values: [Double]
    let tint: Color
    var maxValue: Double = 100
    var showFill: Bool = true

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let points = normalizedPoints(width: width, height: height)

            ZStack {
                if showFill && points.count > 1 {
                    Path { path in
                        path.move(to: CGPoint(x: points[0].x, y: height))
                        for pt in points {
                            path.addLine(to: pt)
                        }
                        path.addLine(to: CGPoint(x: points.last!.x, y: height))
                        path.closeSubpath()
                    }
                    .fill(tint.opacity(0.14))
                }

                if points.count > 1 {
                    Path { path in
                        path.move(to: points[0])
                        for pt in points.dropFirst() {
                            path.addLine(to: pt)
                        }
                    }
                    .stroke(tint, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                } else {
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: height - 1))
                        path.addLine(to: CGPoint(x: width, y: height - 1))
                    }
                    .stroke(tint.opacity(0.25), lineWidth: 1)
                }
            }
        }
    }

    private func normalizedPoints(width: CGFloat, height: CGFloat) -> [CGPoint] {
        guard values.count > 1, width > 0, height > 0 else { return [] }
        let ceiling = max(1, maxValue)
        let stepX = width / CGFloat(values.count - 1)
        let inset: CGFloat = 2
        let usableHeight = max(1, height - inset * 2)

        return values.enumerated().map { index, value in
            let ratio = min(1, max(0, value / ceiling))
            let x = CGFloat(index) * stepX
            let y = inset + usableHeight * (1 - CGFloat(ratio))
            return CGPoint(x: x, y: y)
        }
    }
}

struct MetricBar: View {
    let ratio: Double
    let tint: Color

    var body: some View {
        GeometryReader { proxy in
            let clamped = min(1, max(0, ratio))
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.18))
                Capsule()
                    .fill(tint)
                    .frame(width: max(clamped > 0 ? 4 : 0, proxy.size.width * CGFloat(clamped)))
            }
        }
        .frame(height: 6)
    }
}

func usageColor(for percent: Double) -> Color {
    if percent >= 85 { return .red }
    if percent >= 65 { return .orange }
    return .green
}

func pressureColor(for level: String) -> Color {
    switch level {
    case "높음": return .red
    case "주의": return .orange
    default: return .green
    }
}
