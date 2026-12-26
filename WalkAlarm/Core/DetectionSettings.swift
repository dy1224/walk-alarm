import Foundation
import Observation

/// 걷기 판정·울림 파라미터. 디버그 화면에서 조정하고 UserDefaults에 저장한다.
///
/// 3단계 측정 결과로 DELTA_BV를 0.5 → 0.7로 올렸다(손 떨림 거짓 이동 3/20 → 0/20, 걷기 91% 유지).
/// 값 묶음을 JSON 하나로 저장하고, `AlarmSettings`와 같은 방식으로 `access`/`withMutation`을 직접 부른다.
@MainActor
@Observable
final class DetectionSettings {

    static let shared = DetectionSettings()

    struct Values: Codable, Equatable, Sendable {
        /// 한 번의 변화로 인정할 최소 밝기 차 (Bv).
        var deltaBv = 0.7
        /// 변화 횟수·걸음 증가를 세는 구간 (초).
        var windowSec = 10.0
        /// 이동으로 판정할 최소 변화 횟수.
        var minChanges = 3
        /// 같은 구간 안에서 이동으로 인정할 최소 걸음 증가.
        var minSteps = 5
        /// 다시 울리기까지의 무변화 시간 (초).
        var stillSec = 15.0
        /// "멈춤" 버튼을 눌렀을 때 소리를 미루는 시간 (초).
        var tapGraceSec = 30.0
        /// "도착했어요" 버튼이 활성화되는 누적 이동 시간 (초).
        var unlockSec = 600.0

        static let defaults = Values()

        /// 세션 시작 로그용 한 줄.
        var summary: String {
            String(
                format: "DELTA_BV %.1f · WINDOW %.0fs · MIN_CHANGES %d · MIN_STEPS %d · STILL %.0fs · GRACE %.0fs · UNLOCK %.0fs",
                deltaBv, windowSec, minChanges, minSteps, stillSec, tapGraceSec, unlockSec
            )
        }

        /// 스테퍼의 0.1 단위 덧셈이 0.7999…처럼 쌓이지 않도록 다듬는다.
        func sanitized() -> Values {
            var v = self
            v.deltaBv = (v.deltaBv * 10).rounded() / 10
            v.windowSec = v.windowSec.rounded()
            v.stillSec = v.stillSec.rounded()
            v.tapGraceSec = v.tapGraceSec.rounded()
            v.unlockSec = v.unlockSec.rounded()
            return v
        }

        /// 바뀐 항목만 `이름 이전 → 다음` 형태로.
        func changes(from old: Values) -> [String] {
            var out: [String] = []
            if deltaBv != old.deltaBv { out.append(String(format: "DELTA_BV %.1f → %.1f", old.deltaBv, deltaBv)) }
            if windowSec != old.windowSec { out.append(String(format: "WINDOW_SEC %.0f → %.0f", old.windowSec, windowSec)) }
            if minChanges != old.minChanges { out.append("MIN_CHANGES \(old.minChanges) → \(minChanges)") }
            if minSteps != old.minSteps { out.append("MIN_STEPS \(old.minSteps) → \(minSteps)") }
            if stillSec != old.stillSec { out.append(String(format: "STILL_SEC %.0f → %.0f", old.stillSec, stillSec)) }
            if tapGraceSec != old.tapGraceSec { out.append(String(format: "TAP_GRACE_SEC %.0f → %.0f", old.tapGraceSec, tapGraceSec)) }
            if unlockSec != old.unlockSec { out.append(String(format: "UNLOCK_SEC %.0f → %.0f", old.unlockSec, unlockSec)) }
            return out
        }
    }

    private static let key = "detection.values"
    private static let pauseMigrationKey = "detection.pause30Migrated"

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var stored: Values

    var values: Values {
        get {
            access(keyPath: \.values)
            return stored
        }
        set {
            let next = newValue.sanitized()
            guard next != stored else { return }
            let changes = next.changes(from: stored)
            withMutation(keyPath: \.values) { stored = next }
            if let data = try? JSONEncoder().encode(next) {
                defaults.set(data, forKey: Self.key)
            }
            AppLogger.shared.info("판정값 변경 · \(changes.joined(separator: " · "))", category: "settings")
        }
    }

    var isDefault: Bool { values == .defaults }

    func reset() {
        values = .defaults
    }

    private init() {
        if let data = defaults.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode(Values.self, from: data) {
            stored = saved
        } else {
            stored = Values()
        }
        // 0.7.0: 멈춤 기본값이 60초에서 30초로 바뀌었다. 예전 기본값을 저장해 둔 기기만 한 번 옮긴다.
        if !defaults.bool(forKey: Self.pauseMigrationKey) {
            if stored.tapGraceSec == 60 {
                stored.tapGraceSec = 30
                if let data = try? JSONEncoder().encode(stored) {
                    defaults.set(data, forKey: Self.key)
                }
            }
            defaults.set(true, forKey: Self.pauseMigrationKey)
        }
    }
}
