import Foundation
import Observation

/// 비상 종료: 미션을 할 수 없을 때 알람을 끄는 방법.
///
/// 횟수를 막지 않는다. 대신 이유를 고르고 정해진 문장을 그대로 적어야 하며, 쓴 횟수를 알람 화면에 보여 준다.
/// 이유는 기기 안(UserDefaults)에만 두고 로그·CSV에는 남기지 않는다.
@MainActor
@Observable
final class EmergencyExitLog {

    static let shared = EmergencyExitLog()

    enum Reason: String, Codable, CaseIterable, Identifiable, Sendable {
        case sick, busy, appError, giveUp

        var id: String { rawValue }

        var text: String {
            switch self {
            case .sick: "아픔"
            case .busy: "일정 중"
            case .appError: "앱 오류"
            case .giveUp: "그냥 포기"
            }
        }
    }

    struct Entry: Codable, Equatable, Sendable {
        var date: Date
        var reason: Reason
    }

    /// 그대로 적어야 하는 문장.
    nonisolated static let sentence = "오늘은 미션을 포기하고 알람을 끕니다"

    private static let key = "emergencyExit.entries"
    private static let keepCount = 200

    @ObservationIgnored private let defaults = UserDefaults.standard
    private(set) var entries: [Entry] = []

    private init() {
        if let data = defaults.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = saved
        }
    }

    func add(_ reason: Reason, at date: Date) {
        entries.append(Entry(date: date, reason: reason))
        if entries.count > Self.keepCount {
            entries.removeFirst(entries.count - Self.keepCount)
        }
        if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: Self.key)
        }
    }

    func entriesThisMonth(now: Date) -> [Entry] {
        entries.filter { Calendar.current.isDate($0.date, equalTo: now, toGranularity: .month) }
    }

    /// 예: `아픔 1번 · 그냥 포기 2번`
    func breakdown(now: Date) -> String {
        let month = entriesThisMonth(now: now)
        return Reason.allCases.compactMap { reason in
            let count = month.filter { $0.reason == reason }.count
            return count > 0 ? "\(reason.text) \(count)번" : nil
        }
        .joined(separator: " · ")
    }

    /// 띄어쓰기와 끝의 마침표는 봐준다.
    nonisolated static func matches(_ text: String) -> Bool {
        normalized(text) == normalized(sentence)
    }

    nonisolated private static func normalized(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.filter { !$0.isWhitespace && $0 != "." }
    }
}
