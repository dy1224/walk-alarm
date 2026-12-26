import Foundation
import Observation

/// 알람을 끄면서 적은 "오늘 꼭 할 일" 하나.
///
/// 내용은 기기 안(UserDefaults)에만 둔다. 로그와 CSV는 밖으로 내보낼 수 있으므로 내용을 남기지 않는다.
@MainActor
@Observable
final class DailyTaskStore {

    static let shared = DailyTaskStore()

    struct Entry: Codable, Equatable, Sendable {
        var date: Date
        var text: String
    }

    private static let key = "dailyTask.latest"

    @ObservationIgnored private let defaults = UserDefaults.standard
    private(set) var latest: Entry?

    private init() {
        if let data = defaults.data(forKey: Self.key) {
            latest = try? JSONDecoder().decode(Entry.self, from: data)
        }
    }

    /// 오늘 적은 할 일. 날짜가 바뀌면 nil.
    var todayText: String? {
        guard let latest, Calendar.current.isDateInToday(latest.date) else { return nil }
        return latest.text
    }

    func save(_ text: String, at date: Date) {
        let entry = Entry(date: date, text: Self.trimmed(text))
        latest = entry
        if let data = try? JSONEncoder().encode(entry) {
            defaults.set(data, forKey: Self.key)
        }
    }

    // MARK: - 검사

    nonisolated static func trimmed(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 아무 글자나 눌러 끄는 것을 막는다. 문제가 없으면 nil.
    nonisolated static func problem(with text: String) -> String? {
        let characters = trimmed(text).filter { !$0.isWhitespace }
        if characters.count < 2 {
            return "두 글자 이상 적어 주세요."
        }
        let hasWord = characters.unicodeScalars.contains { scalar in
            // ㅋㅋ, ㅁㄴㅇㄹ처럼 완성되지 않은 한글 낱자는 글자로 치지 않는다.
            let isJamo = (0x1100...0x11FF).contains(scalar.value) || (0x3130...0x318F).contains(scalar.value)
            return scalar.properties.isAlphabetic && !isJamo
        }
        if !hasWord {
            return "알아볼 수 있는 말로 적어 주세요."
        }
        if Set(characters).count < 2 {
            return "같은 글자만 반복하면 끌 수 없어요."
        }
        return nil
    }
}

/// 알람을 끄는 미션 설정.
@MainActor
@Observable
final class MissionSettings {

    static let shared = MissionSettings()

    private static let key = "mission.requiresWalk"

    @ObservationIgnored private let defaults = UserDefaults.standard

    /// true: 산책을 마친 뒤 할 일을 적는다. false: 할 일만 적는다.
    private(set) var requiresWalk: Bool

    private init() {
        requiresWalk = defaults.object(forKey: Self.key) as? Bool ?? true
    }

    func setRequiresWalk(_ value: Bool) {
        guard requiresWalk != value else { return }
        requiresWalk = value
        defaults.set(value, forKey: Self.key)
        AppLogger.shared.info("미션 변경 · \(value ? "산책 + 할 일" : "할 일만")", category: "settings")
    }
}
