import CoreMotion
import Foundation
import Observation

/// 울림 세션 동안의 걸음 수 (CMPedometer).
///
/// 렌즈를 손으로 가렸다 떼면 걷기보다 큰 밝기 변화가 나오므로, MOVING 진입에 걸음 증가를 함께 요구한다.
/// 권한이 없거나 기기가 걸음 수를 못 세면 걸음 조건을 끄고 밝기만으로 판정한다(`isUsable == false`).
///
/// CMPedometer 콜백은 임의의 큐에서 온다. 메인 액터 클로저를 넘기면 Swift 6 런타임 검사에 걸리므로
/// 콜백은 `nonisolated` 함수에서 만들고, 값만 뽑아 메인으로 넘긴다.
@MainActor
@Observable
final class StepCounter {

    static let shared = StepCounter()

    enum Status: Equatable {
        case unavailable, notDetermined, authorized, denied

        var text: String {
            switch self {
            case .unavailable: "이 기기에서 쓸 수 없음"
            case .notDetermined: "아직 묻지 않음"
            case .authorized: "허용됨"
            case .denied: "꺼져 있음"
            }
        }
    }

    private(set) var status: Status = .notDetermined
    /// `start(from:)` 이후 누적 걸음 수.
    private(set) var steps = 0
    private(set) var isCounting = false

    @ObservationIgnored private let pedometer = CMPedometer()
    @ObservationIgnored private var generation = 0

    private init() {
        refreshStatus()
    }

    /// 걸음 조건을 판정에 쓸 수 있는지.
    var isUsable: Bool { status == .authorized }

    func refreshStatus() {
        guard CMPedometer.isStepCountingAvailable() else {
            status = .unavailable
            return
        }
        status = switch CMPedometer.authorizationStatus() {
        case .authorized: .authorized
        case .notDetermined: .notDetermined
        case .denied, .restricted: .denied
        @unknown default: .denied
        }
    }

    /// 알람이 울릴 때 권한 창이 뜨지 않도록, 앱을 켤 때 미리 묻는다.
    func requestAuthorizationIfNeeded() {
        refreshStatus()
        guard status == .notDetermined else { return }
        AppLogger.shared.info("걸음 수 권한 요청", category: "steps")
        let now = Date()
        pedometer.queryPedometerData(
            from: now.addingTimeInterval(-60),
            to: now,
            withHandler: Self.handler { _, code in
                Task { @MainActor in
                    StepCounter.shared.afterAuthorizationQuery(errorCode: code)
                }
            }
        )
    }

    func start(from date: Date) {
        stop()
        refreshStatus()
        generation += 1
        let current = generation
        steps = 0
        guard status != .unavailable, status != .denied else {
            AppLogger.shared.warn("걸음 수를 쓸 수 없어 밝기만으로 판정 · \(status.text)", category: "steps")
            return
        }
        isCounting = true
        pedometer.startUpdates(from: date, withHandler: Self.handler { steps, code in
            Task { @MainActor in
                StepCounter.shared.receive(steps: steps, errorCode: code, generation: current)
            }
        })
        AppLogger.shared.info("걸음 수 세기 시작 · 권한 \(status.text)", category: "steps")
    }

    func stop() {
        guard isCounting else { return }
        pedometer.stopUpdates()
        isCounting = false
        AppLogger.shared.info("걸음 수 세기 끝 · \(steps)걸음", category: "steps")
    }

    // MARK: - 내부

    private func afterAuthorizationQuery(errorCode: Int?) {
        refreshStatus()
        if let errorCode {
            AppLogger.shared.warn("걸음 수 권한 요청 결과 · \(status.text) · 오류 \(errorCode)", category: "steps")
        } else {
            AppLogger.shared.info("걸음 수 권한 요청 결과 · \(status.text)", category: "steps")
        }
    }

    private func receive(steps newSteps: Int?, errorCode: Int?, generation: Int) {
        guard generation == self.generation, isCounting else { return }
        if let errorCode {
            let before = status
            refreshStatus()
            AppLogger.shared.warn("걸음 수 오류 · \(errorCode) · 권한 \(status.text)", category: "steps")
            if before != status, !isUsable {
                AppLogger.shared.warn("걸음 조건을 끄고 밝기만으로 판정", category: "steps")
            }
            return
        }
        if status != .authorized {
            // 값이 들어온다는 것은 권한이 허용됐다는 뜻이다(세션 도중 처음 허용한 경우).
            refreshStatus()
        }
        if let newSteps {
            steps = max(steps, newSteps)
        }
    }

    nonisolated private static func handler(
        _ sink: @escaping @Sendable (Int?, Int?) -> Void
    ) -> CMPedometerHandler {
        { data, error in
            sink(data?.numberOfSteps.intValue, (error as NSError?)?.code)
        }
    }
}
