import Foundation

/// GPS 위치 하나에서 판정에 필요한 값만 뽑은 것. 기록 파일에는 남기지 않는다.
struct GpsSample: Sendable, Equatable {
    var date: Date
    var latitude: Double
    var longitude: Double
    /// 수평 오차 (m). 음수면 쓸 수 없는 값.
    var accuracy: Double
    /// 속력 (m/s). 음수면 쓸 수 없는 값.
    var speed: Double
}

/// GPS만으로 걷고 있는지 판정한다.
///
/// 가만히 있어도 GPS 위치는 몇 미터씩 흔들리고 실내에서는 더 크게 튄다. 그래서 오차가 작은 값만 쓰고,
/// "걷는 속력이 이어짐"과 "실제로 자리를 옮김"을 함께 요구한다. 차·버스 속력은 걷기로 치지 않는다.
struct GpsWalkDetector: Sendable {

    static let windowSec: Double = 10
    static let maxAccuracy: Double = 20
    static let minSpeed: Double = 0.6
    /// 가볍게 뛰는 속력까지. 넘으면 탈것으로 본다.
    static let maxSpeed: Double = 4.0
    static let minSamples = 5
    /// WINDOW 안에서 옮겨야 하는 최소 거리 (m).
    static let minDistance: Double = 6

    private(set) var samples: [GpsSample] = []

    mutating func add(_ sample: GpsSample) {
        guard sample.accuracy >= 0, sample.accuracy <= Self.maxAccuracy else { return }
        if let last = samples.last, sample.date <= last.date { return }
        samples.append(sample)
        samples.removeAll { sample.date.timeIntervalSince($0.date) > Self.windowSec }
    }

    mutating func reset() {
        samples = []
    }

    /// 최근 WINDOW 안의 쓸 만한 값.
    func recent(now: Date) -> [GpsSample] {
        samples.filter { now.timeIntervalSince($0.date) <= Self.windowSec }
    }

    func hasSignal(now: Date) -> Bool {
        !recent(now: now).isEmpty
    }

    /// WINDOW의 처음과 끝 사이 직선 거리 (m).
    func distance(now: Date) -> Double {
        let values = recent(now: now)
        guard let first = values.first, let last = values.last else { return 0 }
        return Self.meters(first, last)
    }

    func isWalking(now: Date) -> Bool {
        let values = recent(now: now)
        guard values.count >= Self.minSamples, let first = values.first, let last = values.last else { return false }
        let walkingCount = values.filter { $0.speed >= Self.minSpeed && $0.speed <= Self.maxSpeed }.count
        guard Double(walkingCount) >= Double(values.count) * 0.7 else { return false }
        let moved = Self.meters(first, last)
        let duration = last.date.timeIntervalSince(first.date)
        guard duration > 0, moved / duration <= Self.maxSpeed else { return false }
        return moved >= Self.minDistance
    }

    private static func meters(_ a: GpsSample, _ b: GpsSample) -> Double {
        let radius = 6_371_000.0
        let toRadians = Double.pi / 180
        let dLat = (b.latitude - a.latitude) * toRadians
        let dLon = (b.longitude - a.longitude) * toRadians * cos((a.latitude + b.latitude) / 2 * toRadians)
        return radius * (dLat * dLat + dLon * dLon).squareRoot()
    }
}
