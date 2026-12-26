import AlarmKit
import Foundation
import Observation
import SwiftUI

/// AlarmKit 알람에 붙는 메타데이터. 담을 것이 없다.
struct WalkAlarmMetadata: AlarmMetadata {}

/// AlarmKit 예약을 한 곳에서 맡는다.
///
/// - 매일 알람 1개 (요일 반복).
/// - 연쇄 알람: 다음 알람 시각 + 2분 간격 15개 (한 번씩 울리는 고정 알람).
///   "미션 시작"을 거치지 않고 시스템 알람이 꺼질 수 있으므로 미리 예약해 두는 것이 유일한 안전망이다.
///   울림 세션이 DISMISSED가 될 때만 남은 연쇄 알람을 취소하고, 다음 알람 시각의 연쇄 알람을 다시 예약한다.
/// - 감시 알람: 울림 세션 중 앱이 강제 종료되면 앱 안의 소리도 끊긴다. 세션 동안 30초 뒤 알람을 걸어 두고
///   15초마다 뒤로 미룬다. 앱이 꺼지면 미룰 수 없으므로 시스템이 그 알람을 울린다.
/// - 디버그용 "1분 뒤 테스트 알람" (+ 테스트 연쇄 알람 15개).
///
/// 시스템 알람 화면에는 "미션 시작" 버튼 하나만 둔다. AlarmKit은 멈춤 버튼을 꼭 요구하므로
/// 멈춤 버튼 자리를 "미션 시작"으로 쓰고, 누르면 알람이 멈추면서 앱이 열리고 울림 세션이 시작된다.
///
/// 예약·취소는 `await`를 끼고 일어나므로, 토글을 빠르게 여러 번 눌러도 알람이
/// 겹치지 않도록 동기화 요청을 하나의 체인으로 줄 세운다.
@MainActor
@Observable
final class AlarmScheduler {

    static let shared = AlarmScheduler()

    enum Authorization: Equatable {
        case notDetermined, authorized, denied

        var text: String {
            switch self {
            case .notDetermined: "아직 묻지 않음"
            case .authorized: "허용됨"
            case .denied: "꺼져 있음"
            }
        }
    }

    /// 디버그 화면에 보여줄 알람 한 줄.
    struct Entry: Identifiable, Equatable {
        let id: UUID
        let kind: String
        let scheduleText: String
        let stateText: String
    }

    /// 본 알람 하나에 딸린 연쇄 알람 묶음.
    struct Chain: Codable, Equatable {
        /// 본 알람 시각. 연쇄 알람은 여기서 2분, 4분 … 30분 뒤.
        var base: Date
        var ids: [UUID]
        var isTest: Bool

        var lastFire: Date { base.addingTimeInterval(AlarmScheduler.chainInterval * Double(AlarmScheduler.chainCount)) }
        /// 이 시각 전까지는 "울림 시간대"로 본다. 앱을 열면 울림 세션을 시작한다.
        var windowEnd: Date { lastFire.addingTimeInterval(60) }
    }

    nonisolated static let chainCount = 15
    nonisolated static let chainInterval: TimeInterval = 120

    /// 앱이 꺼진 뒤 감시 알람이 울리기까지의 최대 시간 (초).
    nonisolated static let guardDelay: TimeInterval = 30
    nonisolated static let guardRenewInterval: TimeInterval = 15
    /// 앱을 다시 열었을 때 끝내지 않은 세션으로 볼 시간 (초).
    nonisolated static let unfinishedWindow: TimeInterval = 1800

    private(set) var authorization: Authorization = .notDetermined
    private(set) var entries: [Entry] = []
    private(set) var lastError: String?
    /// 시스템 알람 화면의 "미션 시작"으로 앱이 열린 시각.
    private(set) var lastMissionStart: Date?
    private(set) var chains: [Chain] = []

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var updatesTask: Task<Void, Never>?
    @ObservationIgnored private var syncChain: Task<Void, Never>?
    @ObservationIgnored private var lastStates: [UUID: String] = [:]
    @ObservationIgnored private var guardIDs: [UUID] = []
    @ObservationIgnored private var retiredGuardIDs: Set<UUID> = []
    @ObservationIgnored private var nextGuardRenewal = Date.distantPast
    @ObservationIgnored private var isRenewingGuard = false
    @ObservationIgnored private var guardFailureLogged = false

    private enum Key {
        static let dailyID = "alarmkit.dailyID"
        static let dailySignature = "alarmkit.dailySignature"
        static let testID = "alarmkit.testID"
        static let chains = "alarmkit.chains"
        static let guardIDs = "alarmkit.guardIDs"
        static let guardRenewedAt = "alarmkit.guardRenewedAt"
    }

    private static let everyDay: [Locale.Weekday] = [
        .sunday, .monday, .tuesday, .wednesday, .thursday, .friday, .saturday,
    ]

    private init() {
        if let data = defaults.data(forKey: Key.chains),
           let saved = try? JSONDecoder().decode([Chain].self, from: data) {
            chains = saved
        }
        guardIDs = (defaults.stringArray(forKey: Key.guardIDs) ?? []).compactMap(UUID.init(uuidString:))
    }

    // MARK: - 상태

    private var dailyID: UUID? {
        get { defaults.string(forKey: Key.dailyID).flatMap(UUID.init(uuidString:)) }
        set { defaults.set(newValue?.uuidString, forKey: Key.dailyID) }
    }

    private var testID: UUID? {
        get { defaults.string(forKey: Key.testID).flatMap(UUID.init(uuidString:)) }
        set { defaults.set(newValue?.uuidString, forKey: Key.testID) }
    }

    /// 매일 알람이 AlarmKit에 실제로 올라가 있는지.
    var isDailyScheduled: Bool {
        guard let dailyID else { return false }
        return entries.contains { $0.id == dailyID }
    }

    /// 매일 알람에 딸린 연쇄 알람 묶음.
    var dailyChain: Chain? {
        chains.first { !$0.isTest }
    }

    /// 테스트 알람·테스트 연쇄 알람이 남아 있는지.
    var hasTestAlarms: Bool {
        chains.contains(where: \.isTest) || entries.contains { $0.kind == "테스트" || $0.kind == "기타" }
    }

    /// 지금이 연쇄 알람 시간대(본 알람 ~ 마지막 연쇄 알람 + 1분)이고 아직 해제하지 않았으면 그 본 알람 시각.
    /// 시스템 알람을 "미션 시작" 없이 끄고 나중에 앱을 연 경우에도 울림 세션을 시작하기 위해 쓴다.
    var pendingSessionBase: Date? {
        let now = Date()
        return chains
            .filter { $0.base <= now && now < $0.windowEnd }
            .map(\.base)
            .max()
    }

    // MARK: - 시작

    /// 앱이 뜰 때 한 번 부른다. 권한·예약 목록을 읽고 알람 상태 변화를 구독한다.
    func start() {
        refreshAuthorization()
        refreshAlarms()
        AppLogger.shared.info(
            "AlarmKit 권한 · \(authorization.text) · 예약 \(entries.count)개 · 연쇄 묶음 \(chains.count)개",
            category: "alarm"
        )

        guard updatesTask == nil else { return }
        let updates = AlarmManager.shared.alarmUpdates
        updatesTask = Task { [weak self] in
            for await alarms in updates {
                self?.receive(alarms)
            }
        }
    }

    func refreshAuthorization() {
        authorization = Self.map(AlarmManager.shared.authorizationState)
    }

    func refreshAlarms() {
        receive((try? AlarmManager.shared.alarms) ?? [])
    }

    // MARK: - 권한

    /// 권한이 없으면 묻는다. 허용되면 true.
    func requestAuthorizationIfNeeded() async -> Bool {
        refreshAuthorization()
        switch authorization {
        case .authorized:
            return true
        case .denied:
            AppLogger.shared.warn("AlarmKit 권한이 꺼져 있어 예약하지 못함", category: "alarm")
            return false
        case .notDetermined:
            do {
                let state = try await AlarmManager.shared.requestAuthorization()
                authorization = Self.map(state)
                AppLogger.shared.info("AlarmKit 권한 요청 결과 · \(authorization.text)", category: "alarm")
                return authorization == .authorized
            } catch {
                report("AlarmKit 권한 요청 실패", error)
                return false
            }
        }
    }

    // MARK: - 동기화

    /// 저장된 설정에 맞춰 매일 알람과 연쇄 알람을 다시 맞춘다.
    ///
    /// 요청은 체인으로 줄 세우고, 실행 시점의 최신 설정을 읽는다.
    /// 이미 맞게 올라가 있으면 아무것도 하지 않는다.
    func requestSync() {
        let previous = syncChain
        syncChain = Task {
            await previous?.value
            await syncDaily()
            await syncDailyChain()
        }
    }

    private func syncDaily() async {
        let settings = AlarmSettings.shared
        let signature = settings.timeText
        refreshAlarms()

        if settings.isEnabled,
           isDailyScheduled,
           defaults.string(forKey: Key.dailySignature) == signature {
            return
        }

        if let id = dailyID {
            do {
                try AlarmManager.shared.cancel(id: id)
                AppLogger.shared.info("매일 알람 예약 취소 · \(Self.short(id))", category: "alarm")
            } catch {
                AppLogger.shared.debug("이전 매일 알람이 이미 없음 · \(Self.short(id))", category: "alarm")
            }
            dailyID = nil
            defaults.removeObject(forKey: Key.dailySignature)
        }

        guard settings.isEnabled else {
            refreshAlarms()
            return
        }
        guard await requestAuthorizationIfNeeded() else {
            refreshAlarms()
            return
        }

        let id = UUID()
        let schedule = Alarm.Schedule.relative(
            Alarm.Schedule.Relative(
                time: Alarm.Schedule.Relative.Time(hour: settings.hour, minute: settings.minute),
                repeats: .weekly(Self.everyDay)
            )
        )
        do {
            _ = try await AlarmManager.shared.schedule(
                id: id,
                configuration: Self.makeConfiguration(id: id, schedule: schedule, title: "일어날 시간이에요")
            )
            dailyID = id
            defaults.set(signature, forKey: Key.dailySignature)
            lastError = nil
            AppLogger.shared.info("매일 알람 예약 · \(signature) · \(Self.short(id))", category: "alarm")
        } catch {
            report("매일 알람 예약 실패", error)
        }
        refreshAlarms()
    }

    /// 다음 알람 시각의 연쇄 알람 15개를 맞춘다.
    private func syncDailyChain() async {
        refreshAlarms()
        let now = Date()
        let inSession = AlarmStateMachine.shared.isInSession

        // 시간대가 끝난 묶음 정리 (세션 중이면 해제할 때 정리한다).
        if !inSession {
            for chain in chains where now >= chain.windowEnd {
                cancelChain(chain, reason: "시간대 지남")
            }
        }

        // 오늘 울림 시간대이거나 세션 중이면 그대로 둔다. 다음 날 묶음은 해제한 뒤 맞춘다.
        if let current = dailyChain, current.base <= now {
            return
        }

        let settings = AlarmSettings.shared
        let target: Date? = (settings.isEnabled && isDailyScheduled) ? settings.nextFireDate : nil
        let present = Set(entries.map(\.id))

        if let current = dailyChain, let target, current.base == target,
           current.ids.count == Self.chainCount, current.ids.allSatisfy({ present.contains($0) }) {
            return
        }
        if let current = dailyChain {
            cancelChain(current, reason: target == nil ? "알람 꺼짐" : "다시 맞춤")
        }
        guard let target else { return }
        await scheduleChain(base: target, isTest: false)
    }

    // MARK: - 연쇄 알람

    private func scheduleChain(base: Date, isTest: Bool) async {
        guard await requestAuthorizationIfNeeded() else { return }
        var ids: [UUID] = []
        for k in 1...Self.chainCount {
            let id = UUID()
            let fireDate = base.addingTimeInterval(Self.chainInterval * Double(k))
            do {
                _ = try await AlarmManager.shared.schedule(
                    id: id,
                    configuration: Self.makeConfiguration(id: id, schedule: .fixed(fireDate), title: "아직 미션이 남았어요")
                )
                ids.append(id)
                AppLogger.shared.debug(
                    "연쇄 알람 \(k)/\(Self.chainCount) · \(AppLogger.stamp(fireDate).prefix(8)) · \(Self.short(id))",
                    category: "alarm"
                )
            } catch {
                report("연쇄 알람 \(k)/\(Self.chainCount) 예약 실패", error)
            }
        }
        let chain = Chain(base: base, ids: ids, isTest: isTest)
        chains.removeAll { $0.isTest == isTest }
        chains.append(chain)
        saveChains()
        let first = AppLogger.stamp(base.addingTimeInterval(Self.chainInterval)).prefix(5)
        let last = AppLogger.stamp(chain.lastFire).prefix(5)
        AppLogger.shared.info(
            "\(isTest ? "테스트 " : "")연쇄 알람 예약 · \(ids.count)/\(Self.chainCount)개 · 2분 간격 · \(first)~\(last) · 기준 \(Self.dayStamp(base))",
            category: "alarm"
        )
        refreshAlarms()
    }

    private func cancelChain(_ chain: Chain, reason: String) {
        let alarms = (try? AlarmManager.shared.alarms) ?? []
        let alerting = Set(alarms.filter { Self.describe($0.state) == "alerting" }.map(\.id))
        var cancelled = 0
        for id in chain.ids {
            if alerting.contains(id) {
                try? AlarmManager.shared.stop(id: id)
            }
            do {
                try AlarmManager.shared.cancel(id: id)
                cancelled += 1
            } catch {
                // 이미 울리고 사라진 고정 알람이다.
            }
        }
        chains.removeAll { $0 == chain }
        saveChains()
        AppLogger.shared.info(
            "\(chain.isTest ? "테스트 " : "")연쇄 알람 취소 · \(reason) · 남아 있던 \(cancelled)개 취소 · 기준 \(Self.dayStamp(chain.base))",
            category: "alarm"
        )
        refreshAlarms()
    }

    private func saveChains() {
        if let data = try? JSONEncoder().encode(chains) {
            defaults.set(data, forKey: Key.chains)
        }
    }

    /// 울림 세션이 DISMISSED가 됐다. 울리고 있는 알람을 멈추고, 이미 시작된 묶음의 남은 연쇄 알람을 모두 취소한다.
    /// 다음 알람 시각의 묶음은 그대로 두고, 없으면 새로 예약한다.
    func finishSession() {
        stopAllAlerting(pressed: "")
        cancelGuards(guardIDs)
        nextGuardRenewal = .distantPast
        let now = Date()
        let started = chains.filter { $0.base <= now }
        if started.isEmpty {
            AppLogger.shared.info("해제 · 취소할 연쇄 알람 없음 (알람 시간대가 아닌 세션)", category: "alarm")
        }
        for chain in started {
            cancelChain(chain, reason: "해제")
            if chain.isTest, let id = testID {
                try? AlarmManager.shared.cancel(id: id)
                testID = nil
            }
        }
        requestSync()
    }

    // MARK: - 감시 알람

    /// 끝내지 않은 울림 세션이 남아 있는지. 앱이 강제 종료된 뒤 다시 열렸을 때 바로 이어 울리기 위해 쓴다.
    var hasUnfinishedSession: Bool {
        guard !guardIDs.isEmpty,
              let renewed = defaults.object(forKey: Key.guardRenewedAt) as? Date else { return false }
        return Date().timeIntervalSince(renewed) < Self.unfinishedWindow
    }

    /// 울림 세션 동안 1초마다 불린다. 15초마다 감시 알람을 30초 뒤로 다시 건다.
    func keepGuardAlive(force: Bool = false) {
        let now = Date()
        guard authorization == .authorized, !isRenewingGuard, force || now >= nextGuardRenewal else { return }
        isRenewingGuard = true
        nextGuardRenewal = now.addingTimeInterval(Self.guardRenewInterval)
        Task {
            await renewGuard()
            isRenewingGuard = false
        }
    }

    private func renewGuard() async {
        let previous = guardIDs
        let id = UUID()
        // 예약 도중 앱이 꺼져도 다음 실행 때 찾을 수 있도록 먼저 적어 둔다.
        guardIDs.append(id)
        saveGuards()
        do {
            _ = try await AlarmManager.shared.schedule(
                id: id,
                configuration: Self.makeConfiguration(
                    id: id,
                    schedule: .fixed(Date().addingTimeInterval(Self.guardDelay)),
                    title: "아직 알람이 끝나지 않았어요"
                )
            )
            guardFailureLogged = false
        } catch {
            // 이전 감시 알람은 그대로 둔다.
            guardIDs.removeAll { $0 == id }
            saveGuards()
            if !guardFailureLogged {
                guardFailureLogged = true
                AppLogger.shared.error("감시 알람 예약 실패 · \(error)", category: "alarm")
            }
            return
        }
        guard AlarmStateMachine.shared.isInSession else {
            // 예약하는 사이에 해제됐다.
            cancelGuards([id])
            return
        }
        defaults.set(Date(), forKey: Key.guardRenewedAt)
        // 새 알람이 걸린 뒤에 이전 것을 지워 빈틈을 만들지 않는다.
        cancelGuards(previous)
    }

    private func cancelGuards(_ ids: [UUID]) {
        for id in ids {
            retiredGuardIDs.insert(id)
            // 이미 울렸거나 사라졌으면 오류가 나므로 무시한다.
            try? AlarmManager.shared.cancel(id: id)
        }
        guardIDs.removeAll { ids.contains($0) }
        saveGuards()
    }

    private func saveGuards() {
        defaults.set(guardIDs.map(\.uuidString), forKey: Key.guardIDs)
    }

    // MARK: - 테스트 알람

    /// 지금부터 `seconds`초 뒤에 한 번 울리는 알람 + 그 뒤 2분 간격 테스트 연쇄 알람 15개.
    /// 테스트 알람은 한 번에 하나만 둔다. 이전 것은 취소한다.
    func scheduleTest(after seconds: TimeInterval) async {
        guard await requestAuthorizationIfNeeded() else { return }
        cancelTests()

        let id = UUID()
        let fireDate = Date().addingTimeInterval(seconds)
        do {
            _ = try await AlarmManager.shared.schedule(
                id: id,
                configuration: Self.makeConfiguration(id: id, schedule: .fixed(fireDate), title: "테스트 알람이에요")
            )
            testID = id
            lastError = nil
            AppLogger.shared.info(
                "테스트 알람 예약 · \(AppLogger.stamp(fireDate)) · \(Self.short(id))",
                category: "alarm"
            )
        } catch {
            report("테스트 알람 예약 실패", error)
            refreshAlarms()
            return
        }
        await scheduleChain(base: fireDate, isTest: true)
    }

    /// 테스트 알람·테스트 연쇄 알람, 그리고 어디에도 속하지 않는 알람을 모두 취소한다.
    func cancelTests() {
        for chain in chains where chain.isTest {
            cancelChain(chain, reason: "테스트 취소")
        }
        refreshAlarms()
        let keep = Set(chains.flatMap(\.ids) + guardIDs + [dailyID].compactMap { $0 })
        for entry in entries where !keep.contains(entry.id) {
            do {
                try AlarmManager.shared.cancel(id: entry.id)
                AppLogger.shared.info("테스트 알람 취소 · \(Self.short(entry.id))", category: "alarm")
            } catch {
                report("테스트 알람 취소 실패", error)
            }
        }
        testID = nil
        refreshAlarms()
    }

    // MARK: - 버튼 인텐트에서 호출

    /// 시스템 알람 화면에서 "미션 시작"을 눌러 앱이 열렸다. 울림 세션을 시작한다.
    func handleMissionStart(alarmID: String) {
        lastMissionStart = Date()
        let label = UUID(uuidString: alarmID).map { kind(of: $0) } ?? "?"
        AppLogger.shared.state("미션 시작 버튼으로 앱 열림 · \(label) · \(alarmID.prefix(8))", category: "alarm")
        stopAllAlerting(pressed: alarmID)
        AlarmStateMachine.shared.start(reason: "미션 시작 · \(label)")
    }

    /// 버튼이 눌린 알람과, 함께 울리고 있는 다른 알람을 모두 멈춘다.
    /// 여러 알람이 같은 시각에 울리면 버튼은 그중 하나에만 전달되기 때문이다.
    private func stopAllAlerting(pressed alarmID: String) {
        if let id = UUID(uuidString: alarmID) {
            // 시스템이 이미 멈췄으면 오류가 나므로 무시한다.
            try? AlarmManager.shared.stop(id: id)
        }
        let others = ((try? AlarmManager.shared.alarms) ?? [])
            .filter { Self.describe($0.state) == "alerting" && $0.id.uuidString != alarmID }
        for alarm in others {
            do {
                try AlarmManager.shared.stop(id: alarm.id)
                AppLogger.shared.state("함께 울리던 알람도 멈춤 · \(kind(of: alarm.id)) · \(Self.short(alarm.id))", category: "alarm")
            } catch {
                report("함께 울리던 알람 멈추기 실패", error)
            }
        }
        refreshAlarms()
    }

    // MARK: - 내부

    nonisolated private static func makeConfiguration(
        id: UUID,
        schedule: Alarm.Schedule,
        title: LocalizedStringResource
    ) -> AlarmManager.AlarmConfiguration<WalkAlarmMetadata> {
        let alert = AlarmPresentation.Alert(
            title: title,
            stopButton: AlarmButton(text: "미션 시작", textColor: Theme.night, systemImageName: "figure.walk")
        )
        let attributes = AlarmAttributes<WalkAlarmMetadata>(
            presentation: AlarmPresentation(alert: alert),
            metadata: WalkAlarmMetadata(),
            tintColor: Theme.dawnWarm
        )
        return AlarmManager.AlarmConfiguration<WalkAlarmMetadata>(
            countdownDuration: nil,
            schedule: schedule,
            attributes: attributes,
            stopIntent: StartMissionIntent(alarmID: id.uuidString)
        )
    }

    private func kind(of id: UUID) -> String {
        if id == dailyID { return "매일" }
        for chain in chains {
            if let index = chain.ids.firstIndex(of: id) {
                return "\(chain.isTest ? "테스트 연쇄" : "연쇄") \(index + 1)"
            }
        }
        if id == testID { return "테스트" }
        if guardIDs.contains(id) || retiredGuardIDs.contains(id) { return "감시" }
        return "기타"
    }

    /// AlarmKit이 알려 준 목록으로 화면을 갱신하고, 상태가 바뀐 알람만 로그에 남긴다.
    /// 새로 울리기 시작한 알람이 있으면 상태 머신에 알린다.
    private func receive(_ alarms: [Alarm]) {
        var next: [UUID: String] = [:]
        var newlyAlerting: [(id: UUID, kind: String)] = []
        var list: [Entry] = []
        for alarm in alarms {
            let label = kind(of: alarm.id)
            let state = Self.describe(alarm.state)
            next[alarm.id] = state
            if lastStates[alarm.id] != state {
                // 감시 알람은 15초마다 새로 걸리므로 울릴 때만 남긴다.
                if label != "감시" || state == "alerting" {
                    AppLogger.shared.state("알람 상태 · \(label) · \(Self.short(alarm.id)) · \(state)", category: "alarm")
                }
                if state == "alerting" {
                    newlyAlerting.append((alarm.id, label))
                }
            }
            list.append(Entry(
                id: alarm.id,
                kind: label,
                scheduleText: Self.describe(alarm.schedule),
                stateText: state
            ))
        }
        entries = list
        for id in lastStates.keys where next[id] == nil && !retiredGuardIDs.contains(id) {
            AppLogger.shared.state("알람 목록에서 빠짐 · \(Self.short(id))", category: "alarm")
        }
        lastStates = next

        for alarm in newlyAlerting {
            if AlarmStateMachine.shared.alarmDidAlert(alarm.kind) {
                try? AlarmManager.shared.stop(id: alarm.id)
            }
        }
    }

    private func report(_ what: String, _ error: any Error) {
        lastError = "\(what): \(error.localizedDescription)"
        AppLogger.shared.error("\(what) · \(error)", category: "alarm")
    }

    private static func map(_ state: AlarmManager.AuthorizationState) -> Authorization {
        switch state {
        case .authorized: .authorized
        case .denied: .denied
        case .notDetermined: .notDetermined
        @unknown default: .notDetermined
        }
    }

    private static func describe(_ state: Alarm.State) -> String {
        switch state {
        case .scheduled: "scheduled"
        case .countdown: "countdown"
        case .paused: "paused"
        case .alerting: "alerting"
        @unknown default: "unknown"
        }
    }

    private static func describe(_ schedule: Alarm.Schedule?) -> String {
        switch schedule {
        case .fixed(let date):
            return "한 번 · \(AppLogger.stamp(date).prefix(8))"
        case .relative(let relative):
            return String(format: "매일 · %02d:%02d", relative.time.hour, relative.time.minute)
        case nil:
            return "일정 없음"
        @unknown default:
            return "알 수 없음"
        }
    }

    /// `11-06 07:00` 형태.
    static func dayStamp(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.month, .day], from: date)
        return String(format: "%02d-%02d ", c.month ?? 0, c.day ?? 0) + AppLogger.stamp(date).prefix(5)
    }

    private static func short(_ id: UUID) -> String {
        String(id.uuidString.prefix(8))
    }
}
