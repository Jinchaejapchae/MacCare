#if os(Windows)
import Foundation
import SwiftCrossUI
import MacCareCore

// 맥 SwiftUI의 .primary / .secondary / accentColor 에 해당하는 색 (SwiftCrossUI엔 없음)
enum Palette {
    static let primary = Color.adaptive(light: Color(white: 0.1), dark: Color(white: 0.95))
    static let secondary = Color.gray
    static let tertiary = Color.gray.opacity(0.7)
    static let accent = Color.blue
    static let panel = Color.adaptive(light: Color(white: 1.0), dark: Color(white: 0.17))
    static let banner = Color.gray.opacity(0.08)
}

/// 맥 `SparklineView`와 같은 모양: 채운 영역 + 둥근 선.
struct SparklineView: View {
    let values: [Double]
    let tint: Color
    var maxValue: Double = 100
    var showFill: Bool = true

    var body: some View {
        ZStack {
            if values.count > 1 {
                if showFill {
                    SparklineShape(values: values, maxValue: maxValue, closed: true)
                        .fill(tint.opacity(0.14))
                }
                SparklineShape(values: values, maxValue: maxValue, closed: false)
                    .stroke(tint, style: StrokeStyle(width: 1.6, cap: .round, join: .round))
            } else {
                SparklineShape(values: [0, 0], maxValue: maxValue, closed: false)
                    .stroke(tint.opacity(0.25), style: StrokeStyle(width: 1))
            }
        }
    }
}

struct SparklineShape: Shape {
    let values: [Double]
    let maxValue: Double
    let closed: Bool

    func path(in bounds: Path.Rect) -> Path {
        guard values.count > 1, bounds.width > 0, bounds.height > 0 else { return Path() }
        let ceiling = max(1, maxValue)
        let stepX = bounds.width / Double(values.count - 1)
        let inset = 2.0
        let usable = max(1, bounds.height - inset * 2)
        let points: [SIMD2<Double>] = values.enumerated().map { index, value in
            let ratio = min(1, max(0, value / ceiling))
            return SIMD2(bounds.x + Double(index) * stepX, bounds.y + inset + usable * (1 - ratio))
        }

        var path = Path()
        if closed {
            path = path.move(to: SIMD2(points[0].x, bounds.maxY))
            for point in points {
                path = path.addLine(to: point)
            }
            path = path.addLine(to: SIMD2(points[points.count - 1].x, bounds.maxY))
            path = path.addLine(to: SIMD2(points[0].x, bounds.maxY))
        } else {
            path = path.move(to: points[0])
            for point in points.dropFirst() {
                path = path.addLine(to: point)
            }
        }
        return path
    }
}

/// 맥 `MetricBar`: 캡슐 모양 사용률 막대.
struct MetricBar: View {
    let ratio: Double
    let tint: Color

    var body: some View {
        GeometryReader { proxy in
            let clamped = min(1, max(0, ratio))
            let width = max(clamped > 0 ? 4 : 0, proxy.size.width * clamped)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Palette.secondary.opacity(0.18))
                    .frame(width: proxy.size.width, height: 6)
                Capsule()
                    .fill(tint)
                    .frame(width: width, height: 6)
            }
        }
        .frame(height: 6)
    }
}

/// 작은 둥근 배지 (예: "주의", "P1", "AI")
struct Badge: View {
    let text: String
    let tint: Color
    var size: Double = 9

    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .semibold))
            .foregroundColor(tint)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(tint.opacity(0.16))
            .cornerRadius(8)
    }
}

/// 맥 `panelBox`: 테두리가 있는 카드.
struct PanelBox<Content: View>: View {
    var stroke: Color = Palette.secondary.opacity(0.2)
    var content: Content

    init(stroke: Color = Palette.secondary.opacity(0.2), @ViewBuilder content: () -> Content) {
        self.stroke = stroke
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.panel)
        .cornerRadius(8)
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(stroke, style: StrokeStyle(width: 1))
        }
    }
}

struct StatMini: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.system(size: 10))
                .foregroundColor(Palette.secondary)
            Text(value)
                .font(.caption.weight(.medium))
        }
    }
}

/// 맥 `Label(title, systemImage:)` 대용: 기호 + 글자.
struct SymbolLabel: View {
    let title: String
    let symbol: String
    var font: Font = .caption.weight(.medium)

    var body: some View {
        HStack(spacing: 5) {
            Text(symbol).font(font)
            Text(title).font(font)
        }
    }
}

/// 선택지 표시용 (Picker는 값의 description을 보여 준다)
struct Choice<Value: Equatable>: Equatable, CustomStringConvertible {
    let value: Value
    let label: String
    var description: String { label }

    static func == (lhs: Choice, rhs: Choice) -> Bool { lhs.value == rhs.value }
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

func riskColor(_ risk: CleanupRiskLevel) -> Color {
    switch risk {
    case .safe: return .green
    case .review: return .orange
    case .destructive: return .red
    }
}

func priorityColor(_ priority: CleanupPriority) -> Color {
    switch priority {
    case .p1: return .red
    case .p2: return .orange
    case .p3: return .blue
    }
}
#endif
