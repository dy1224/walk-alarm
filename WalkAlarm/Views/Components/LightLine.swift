import SwiftUI

/// 화면을 가로지르는 가느다란 빛의 선.
///
/// - 흐름(MOVING): 최근 Bv 모양을 따라 출렁이고, 그 위로 물결이 흐른다.
/// - 경고(RINGING): 평평해지고 Signal 색으로 깜빡인다.
/// - 고요(GRACE): 평평하고 흐릿하다.
/// "동작 줄이기"가 켜져 있으면 시간에 따라 움직이지 않는다.
struct LightLine: View {

    enum Mode: Equatable {
        case flowing, alert, calm
    }

    let samples: [Double]
    let mode: Mode
    let reduceMotion: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
            Canvas { g, size in
                let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
                let path = Self.path(in: size, samples: samples, mode: mode, time: t)

                let color: Color
                let alpha: Double
                switch mode {
                case .flowing:
                    color = Theme.dawnWarm
                    alpha = 0.95
                case .alert:
                    color = Theme.signal
                    alpha = reduceMotion ? 0.9 : 0.3 + 0.7 * (0.5 + 0.5 * sin(t * 2 * .pi * 1.1))
                case .calm:
                    color = Theme.ink
                    alpha = 0.45
                }

                var glow = g
                glow.addFilter(.blur(radius: 7))
                glow.stroke(path, with: .color(color.opacity(alpha * 0.6)), lineWidth: 6)
                g.stroke(path, with: .color(color.opacity(alpha)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    nonisolated private static func path(in size: CGSize, samples: [Double], mode: Mode, time: Double) -> Path {
        let mid = size.height / 2
        let segments = 96
        let shape = mode == .flowing ? normalized(samples) : []
        var path = Path()
        for i in 0...segments {
            let u = Double(i) / Double(segments)
            var y = 0.0
            if mode == .flowing {
                y += value(shape, at: u) * 0.30
                y += sin(u * 2 * .pi * 1.6 - time * 2.4) * 0.10
                // 양 끝은 가운데로 모은다.
                y *= sin(u * .pi)
            }
            let point = CGPoint(x: size.width * CGFloat(u), y: mid - CGFloat(y) * size.height)
            if i == 0 {
                path.move(to: point)
            } else {
                path.addLine(to: point)
            }
        }
        return path
    }

    /// 평균을 0으로, 가장 큰 차이를 ±1로. 작은 흔들림을 부풀리지 않도록 최소 1 Bv로 나눈다.
    nonisolated private static func normalized(_ values: [Double]) -> [Double] {
        guard !values.isEmpty else { return [] }
        let mean = values.reduce(0, +) / Double(values.count)
        let spread = max(values.map { abs($0 - mean) }.max() ?? 0, 1)
        return values.map { ($0 - mean) / spread }
    }

    /// 0~1 위치의 값을 선형 보간으로.
    nonisolated private static func value(_ values: [Double], at u: Double) -> Double {
        guard values.count > 1 else { return 0 }
        let x = u * Double(values.count - 1)
        let i = min(Int(x), values.count - 2)
        let f = x - Double(i)
        return values[i] * (1 - f) + values[i + 1] * f
    }
}
