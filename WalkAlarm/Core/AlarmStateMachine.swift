import AVFoundation
import Foundation
import Observation
import SwiftUI
import UIKit

/// 울림 세션의 상태 머신. 상태 전환은 `transition(to:reason:)` 한 곳에서만 일어나고, 전환마다 로그를 남긴다.
///
/// ```
/// IDLE → (알람 시각) → RINGING
/// RINGING → (GPS 이동 또는 [밝기 연속 변화 + 걸음 증가]) → MOVING
/// MOVING → (GPS 이동도 없고 [밝기 변화 + 걸음]도 없음 / 앱 이탈) → RINGING
/// RINGING·MOVING → (30초 멈춤 버튼) → GRACE
/// GRACE → (TAP_GRACE_SEC 경과) → RINGING
/// GRACE → (다시 이동 시작) → MOVING
/// MOVING·GRACE → (도착했어요 버튼, 누적 ≥ UNLOCK_SEC) → WRITING
/// WRITING → (오늘 꼭 할 일을 적음) → DISMISSED
/// RINGING·MOVING·GRACE → (비상 종료: 이유 + 문장) → DISMISSED
/// WRITING → (입력 없이 WRITING_IDLE_SEC 경과 / 앱 이탈) → RINGING
/// ```
///
/// - MOVING에서만 소리가 멈추고 누적 이동 시간이 쌓인다.
/// - GRACE는 소리만 멈추고 누적은 쌓지 않는다(엘리베이터·신호등용).
/// - 앱을 벗어나면 카메라가 멈추므로 바로 RINGING으로 돌아가 계속 울린다.
/// - WRITING은 소리를 멈춘다. 한 번 도착했으면 다시 울려도 더 걷지 않고 바로 WRITING으로 돌아갈 수 있다.
/// - 산책을 끈 설정(`MissionSettings.requiresWalk == false`)이면 RINGING에서 바로 WRITING으로 간다.
/// - DISMISSED에서 남은 연쇄 알람을 모두 취소한다(`AlarmScheduler.finishSession()`).
///
/// 1초마다 카메라가 모은 프레임의 Bv 평균으로 판정한다(3단계 `BrightnessModel`과 같은 방식).
@MainActor
@Observable
final class AlarmStateMachine {

    static let shared = AlarmStateMachine()

    enum State: String, Equatable, Sendable {
        case idle, ringing, moving, grace, writing, dismissed

        var name: String { rawValue.uppercased() }
    }

    /// 할 일을 적다가 이만큼 입력이 없으면 다시 울린다 (초).
    static let writingIdleSec: Double = 60
    /// 앱이 화면에 있는데 이만큼 밝기를 못 읽으면 카메라 문제로 본다 (초).
    static let cameraStallSec: Double = 20

    // MARK: - 화면에 보이는 값

    private(set) var state: State = .idle
    /// 세션을 시작한 이유 (미션 시작 버튼, 알람 울림, 테스트 …).
    private(set) var reason = ""
    private(set) var startedAt: Date?
    private(set) var dismissedAt: Date?
    /// 누적 이동 시간 (MOVING에서만 쌓인다).
    private(set) var movingSeconds: Double = 0
    private(set) var graceRemaining: Double = 0
    /// 이번 세션에 산책이 필요한지. 세션을 시작할 때 정하고 도중에 바꾸지 않는다.
    private(set) var requiresWalk = true
    /// 이번 세션에서 "도착했어요"를 눌렀는지.
    private(set) var hasArrived = false
    /// 적고 있는 할 일. 다시 울려도 남겨 둔다.
    private(set) var draft = ""
    private(set) var writingRemaining: Double = 0
    /// 비상 종료로 끝난 세션이면 true.
    private(set) var endedByEmergency = false
    private(set) var changesInWindow = 0
    private(set) var stepsInWindow = 0
    private(set) var stillSeconds: Double = 0
    /// GPS가 지금 걷고 있다고 보는지.
    private(set) var isGpsWalking = false
    private(set) var hasGpsSignal = false
    private(set) var currentBv: Double?
    /// 빛의 선을 그릴 최근 Bv (최대 30초).
    private(set) var recentBv: [Double] = []
    private(set) var volume: Float = 1
    private(set) var isCameraRunning = false
    private(set) var cameraProblem: String?
    private(set) var sessionFile: URL?

    // MARK: - 내부 상태

    @ObservationIgnored private let meter: BrightnessMeter
    @ObservationIgnored private let sound: AlarmSound
    @ObservationIgnored private let recorder: RingRecorder
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var previousBv: Double?
    @ObservationIgnored private var changeTimes: [Date] = []
    @ObservationIgnored private var lastChangeAt: Date?
    @ObservationIgnored private var stateEnteredAt = Date()
    @ObservationIgnored private var graceStartedAt: Date?
    @ObservationIgnored private var lastInputAt: Date?
    @ObservationIgnored private var noBvSince: Date?
    @ObservationIgnored private var isCameraStalled = false
    @ObservationIgnored private var lastTickAt = Date()
    @ObservationIgnored private var stepSamples: [(date: Date, steps: Int)] = []
    @ObservationIgnored private var previousTotalSteps = 0
    /// 걸음 수가 마지막으로 늘어난 시각.
    @ObservationIgnored private var lastStepAt: Date?
    /// GPS로 걷는다고 본 마지막 시각.
    @ObservationIgnored private var lastGpsWalkAt: Date?
    @ObservationIgnored private var pendingEvents: [String] = []
    @ObservationIgnored private var isSceneActive = true
    @ObservationIgnored private var unlockLogged = false
    @ObservationIgnored private var stepBlockLogged = false

    private init() {
        meter = BrightnessMeter { _ in }
        sound = AlarmSound()
        recorder = RingRecorder()
    }

    // MARK: - 파생 값

    var isInSession: Bool { state != .idle && state != .dismissed }
    /// 울림 화면을 덮어 보여 줄지.
    var isPresented: Bool { state != .idle }

    private var params: DetectionSettings.Values { DetectionSettings.shared.values }

    var unlockSec: Double { max(params.unlockSec, 1) }
    var progress: Double { min(movingSeconds / unlockSec, 1) }
    var remainingSeconds: Double { max(unlockSec - movingSeconds, 0) }
    var isUnlocked: Bool { movingSeconds >= unlockSec }
    /// 할 일 적기로 넘어갈 수 있는지. 누적이 차도 처음에는 MOVING·GRACE에서만 넘어간다.
    var canArrive: Bool {
        switch state {
        case .ringing: !requiresWalk || hasArrived || isWalkBlocked
        case .moving, .grace: !requiresWalk || isUnlocked || isWalkBlocked
        default: false
        }
    }
    /// 카메라도 GPS도 쓸 수 없어 걷는지 알 수 없는지. 이때는 산책 없이 할 일만 적고 끈다.
    var isWalkBlocked: Bool { requiresWalk && cameraProblem != nil && !LocationTracker.shared.isUsable }
    /// 걸음 조건을 쓰는지. 권한이 없으면 밝기만으로 판정한다.
    var stepsRequired: Bool { StepCounter.shared.isUsable }

    var previewSession: AVCaptureSession { meter.previewSession }

    // MARK: - 바깥에서 부르는 것

    /// IDLE → RINGING. 알람 화면 "미션 시작", AlarmKit 알람 울림, 연쇄 알람 시간대에 앱 열림, 디버그 테스트에서 부른다.
    func start(reason: String) {
        guard state == .idle else {
            AppLogger.shared.info("울림 시작 요청 무시 · 이미 \(state.name) · \(reason)", category: "machine")
            return
        }
        if BrightnessModel.shared.isMeasuring {
            BrightnessModel.shared.stop()
            AppLogger.shared.info("측정 탭 측정을 멈추고 울림 시작", category: "machine")
        }

        let now = Date()
        self.reason = reason
        startedAt = now
        dismissedAt = nil
        movingSeconds = 0
        graceRemaining = 0
        requiresWalk = MissionSettings.shared.requiresWalk
        hasArrived = false
        draft = ""
        writingRemaining = 0
        endedByEmergency = false
        noBvSince = nil
        isCameraStalled = false
        currentBv = nil
        recentBv = []
        previousBv = nil
        previousTotalSteps = 0
        cameraProblem = nil
        unlockLogged = false
        stepBlockLogged = false
        pendingEvents = []
        lastTickAt = now
        isSceneActive = UIApplication.shared.applicationState == .active
        sessionFile = recorder.begin(at: now, reason: reason)

        AppLogger.shared.info(
            "울림 세션 시작 · \(reason) · \(requiresWalk ? "산책 + 할 일" : "할 일만") · \(params.summary) · 걸음 권한 \(StepCounter.shared.status.text)",
            category: "machine"
        )
        transition(to: .ringing, reason: reason)
        // 앱이 강제 종료돼도 시스템 알람이 이어서 울리게 한다.
        AlarmScheduler.shared.keepGuardAlive(force: true)

        sound.start()
        StepCounter.shared.start(from: now)
        if requiresWalk { LocationTracker.shared.start() }
        // 화면이 꺼지면 앱을 벗어난 것이 되어 다시 울린다. 걷는 동안 화면을 켜 둔다.
        UIApplication.shared.isIdleTimerDisabled = true

        tickTask?.cancel()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self?.tick()
            }
        }
        Task { await startCamera() }
    }

    /// "30초 멈춤" 버튼. RINGING·MOVING → GRACE.
    func pause() {
        // 산책 없는 미션은 바로 적고 끌 수 있으므로 소리 미루기를 두지 않는다.
        guard requiresWalk else { return }
        switch state {
        case .ringing, .moving:
            AppLogger.shared.state("멈춤 버튼 · \(state.name)", category: "machine")
            pendingEvents.append("pause")
            transition(to: .grace, reason: "멈춤 버튼")
        case .grace:
            AppLogger.shared.debug("유예 중 멈춤 버튼 · 무시 · 남은 \(Int(graceRemaining.rounded(.up)))초", category: "machine")
            pendingEvents.append("pause-ignored")
        default:
            break
        }
    }

    /// "도착했어요" 버튼. 할 일 적기(WRITING)로 넘어간다.
    func arrive() {
        guard canArrive else {
            AppLogger.shared.warn(
                "도착했어요 무시 · \(state.name) · 누적 \(Self.clock(movingSeconds)) / \(Self.clock(unlockSec))",
                category: "machine"
            )
            return
        }
        pendingEvents.append("arrive")
        hasArrived = true
        transition(to: .writing, reason: !requiresWalk ? "할 일 적기" : (isUnlocked ? "도착했어요" : "카메라 문제로 산책 건너뜀"))
    }

    /// 할 일 입력이 바뀌었다. 실제로 내용이 바뀔 때만 제한 시간을 다시 센다.
    func updateDraft(_ text: String) {
        guard state == .writing, text != draft else { return }
        draft = text
        lastInputAt = Date()
        writingRemaining = Self.writingIdleSec
    }

    /// 할 일을 저장하고 알람을 끈다. WRITING → DISMISSED.
    /// - Returns: 끌 수 없는 이유. 저장했으면 nil.
    func submitTask() -> String? {
        guard state == .writing else { return nil }
        if let problem = DailyTaskStore.problem(with: draft) {
            AppLogger.shared.info("할 일 다시 적기 · \(problem)", category: "machine")
            pendingEvents.append("task-rejected")
            return problem
        }
        DailyTaskStore.shared.save(draft, at: Date())
        // 로그와 CSV에는 내용 대신 글자 수만 남긴다.
        transition(to: .dismissed, reason: "할 일 적음 \(DailyTaskStore.trimmed(draft).count)자")
        return nil
    }

    /// 비상 종료. 문장이 맞으면 기록을 남기고 알람을 끈다. RINGING·MOVING·GRACE → DISMISSED.
    @discardableResult
    func emergencyStop(reason: EmergencyExitLog.Reason, text: String) -> Bool {
        guard state == .ringing || state == .moving || state == .grace,
              EmergencyExitLog.matches(text) else { return false }
        endedByEmergency = true
        EmergencyExitLog.shared.add(reason, at: Date())
        // 이유는 로그와 CSV에 남기지 않는다.
        transition(to: .dismissed, reason: "비상 종료")
        return true
    }

    /// 해제 화면을 닫는다. DISMISSED → IDLE.
    func close() {
        transition(to: .idle, reason: "해제 화면 닫음")
    }

    /// 앱 상태 변화. 백그라운드로 가면 카메라가 멈추므로 바로 RINGING으로 돌아간다.
    func scenePhaseChanged(_ phase: ScenePhase) {
        isSceneActive = phase == .active
        guard isInSession else { return }
        switch phase {
        case .background:
            previousBv = nil
            pendingEvents.append("background")
            if state == .moving || state == .grace || state == .writing {
                transition(to: .ringing, reason: "앱 이탈")
            } else {
                AppLogger.shared.state("앱 이탈 · 계속 울림", category: "machine")
            }
            sound.ensurePlaying()
        case .active:
            previousBv = nil
            pendingEvents.append("active")
            AppLogger.shared.info("앱으로 돌아옴 · \(state.name)", category: "machine")
            Task { await startCamera() }
        case .inactive:
            pendingEvents.append("inactive")
        @unknown default:
            break
        }
    }

    /// AlarmKit 알람이 울리기 시작했다.
    /// - Returns: 앱이 이미 화면에서 울림 세션 중이라 시스템 알람을 멈춰도 되면 true.
    func alarmDidAlert(_ description: String) -> Bool {
        if state == .idle {
            start(reason: "알람 울림 · \(description)")
            return false
        }
        pendingEvents.append("system-alarm")
        let foreground = isSceneActive && isInSession
        AppLogger.shared.info(
            "세션 중 시스템 알람 울림 · \(description) · \(state.name)\(foreground ? " · 앱 화면에 있어 시스템 알람은 멈춤" : "")",
            category: "machine"
        )
        return foreground
    }

    // MARK: - 전환 (유일한 곳)

    private static func isAllowed(_ from: State, _ to: State) -> Bool {
        switch (from, to) {
        case (.idle, .ringing),
             (.ringing, .moving), (.ringing, .grace), (.ringing, .writing), (.ringing, .dismissed),
             (.moving, .ringing), (.moving, .grace), (.moving, .writing), (.moving, .dismissed),
             (.grace, .ringing), (.grace, .moving), (.grace, .writing), (.grace, .dismissed),
             (.writing, .ringing), (.writing, .dismissed),
             (.dismissed, .idle):
            return true
        default:
            return false
        }
    }

    private func transition(to next: State, reason: String) {
        let previous = state
        guard previous != next else { return }
        guard Self.isAllowed(previous, next) else {
            AppLogger.shared.warn("허용되지 않은 전환 무시 · \(previous.name) → \(next.name) · \(reason)", category: "machine")
            return
        }
        let now = Date()
        state = next
        stateEnteredAt = now
        AppLogger.shared.state(
            "\(previous.name) → \(next.name) · \(reason) · 누적 \(Self.clock(movingSeconds))",
            category: "machine"
        )
        pendingEvents.append("\(previous.name)>\(next.name) \(reason)")

        switch next {
        case .ringing:
            sound.ring()
            resetWindow()
        case .moving:
            sound.silence()
            stepBlockLogged = false
        case .grace:
            sound.silence()
            graceStartedAt = now
            graceRemaining = params.tapGraceSec
            // 다시 이동했다고 보려면 멈춤을 누른 뒤의 새 변화·걸음이 있어야 한다.
            resetWindow()
        case .writing:
            sound.silence()
            lastInputAt = now
            writingRemaining = Self.writingIdleSec
        case .dismissed:
            dismissedAt = now
            endSession(at: now)
        case .idle:
            break
        }
    }

    // MARK: - 1초 판정

    private func tick() {
        guard isInSession else { return }
        AlarmScheduler.shared.keepGuardAlive()
        let now = Date()
        let p = params
        let dt = min(max(now.timeIntervalSince(lastTickAt), 0), 2)
        lastTickAt = now

        // 앱이 화면에 없으면 밝기 데이터가 없는 것으로 본다(= 변화 없음).
        let summary = meter.drain()
        let b = isSceneActive ? summary.meanBv : nil

        watchCamera(hasBv: b != nil, now: now)

        var delta: Double?
        var significant = false
        if let b, let previousBv {
            delta = b - previousBv
            significant = abs(b - previousBv) >= p.deltaBv
        }
        previousBv = b
        currentBv = b
        if let b {
            recentBv.append(b)
            if recentBv.count > 30 { recentBv.removeFirst(recentBv.count - 30) }
        }

        if significant {
            changeTimes.append(now)
            lastChangeAt = now
        }
        changeTimes.removeAll { now.timeIntervalSince($0) > p.windowSec }
        changesInWindow = changeTimes.count
        stillSeconds = now.timeIntervalSince(lastChangeAt ?? stateEnteredAt)

        let totalSteps = StepCounter.shared.steps
        if totalSteps > previousTotalSteps { lastStepAt = now }
        previousTotalSteps = totalSteps
        stepSamples.append((now, totalSteps))
        stepSamples.removeAll { now.timeIntervalSince($0.date) > p.windowSec }
        stepsInWindow = max(totalSteps - (stepSamples.first?.steps ?? totalSteps), 0)

        let brightnessOK = changesInWindow >= p.minChanges
        let stepsOK = !stepsRequired || stepsInWindow >= p.minSteps
        // 앱 밖에서는 GPS도 보지 않는다. 앱을 벗어나면 계속 울려야 한다.
        isGpsWalking = isSceneActive && LocationTracker.shared.isWalking(now: now)
        hasGpsSignal = isSceneActive && LocationTracker.shared.hasSignal(now: now)
        if isGpsWalking { lastGpsWalkAt = now }
        // 둘 중 하나면 산책으로 본다: GPS 이동, 또는 밝기 변화(+ 걸음).
        let movementDetected = isGpsWalking || (brightnessOK && stepsOK)
        let movementReason = isGpsWalking
            ? "GPS 이동"
            : "밝기 변화 \(changesInWindow)회 + 걸음 \(stepsRequired ? "\(stepsInWindow)" : "조건 꺼짐")"

        switch state {
        case .ringing:
            if !requiresWalk { break }
            if movementDetected {
                creditDetectionTime(now: now)
                transition(to: .moving, reason: movementReason)
            } else {
                logStepBlockIfNeeded(brightnessOK: brightnessOK, stepsOK: stepsOK)
            }

        case .moving:
            let before = movingSeconds
            movingSeconds += dt
            if Int(before) / 30 != Int(movingSeconds) / 30 {
                AppLogger.shared.info(
                    "누적 이동 \(Self.clock(movingSeconds)) / \(Self.clock(unlockSec)) · 걸음 \(totalSteps)",
                    category: "machine"
                )
            }
            if isUnlocked, !unlockLogged {
                unlockLogged = true
                AppLogger.shared.state("UNLOCK_SEC 도달 · 도착했어요 활성화 · 누적 \(Self.clock(movingSeconds))", category: "machine")
                pendingEvents.append("unlocked")
            }
            // GPS로 이동 중이면 밝기가 고른 야외에서도 이동으로 본다.
            let gpsStill = lastGpsWalkAt.map { now.timeIntervalSince($0) } ?? .infinity
            if gpsStill >= p.stillSec {
                if stillSeconds >= p.stillSec {
                    transition(to: .ringing, reason: "GPS 이동·밝기 변화 없음 \(Int(stillSeconds))초")
                } else if stepsRequired {
                    // 이동을 시작한 뒤 서서 렌즈만 가렸다 떼는 경우를 막는다.
                    let stepStill = now.timeIntervalSince(lastStepAt ?? stateEnteredAt)
                    if stepStill >= p.stillSec {
                        transition(to: .ringing, reason: "GPS 이동·걸음 없음 \(Int(stepStill))초")
                    }
                }
            }

        case .grace:
            let elapsed = now.timeIntervalSince(graceStartedAt ?? now)
            graceRemaining = max(p.tapGraceSec - elapsed, 0)
            if graceRemaining <= 0 {
                transition(to: .ringing, reason: "유예 \(Int(p.tapGraceSec))초 끝")
            } else if movementDetected {
                creditDetectionTime(now: now)
                transition(to: .moving, reason: "다시 이동 · \(movementReason)")
            } else {
                logStepBlockIfNeeded(brightnessOK: brightnessOK, stepsOK: stepsOK)
            }

        case .writing:
            let idle = now.timeIntervalSince(lastInputAt ?? now)
            writingRemaining = max(Self.writingIdleSec - idle, 0)
            if writingRemaining <= 0 {
                transition(to: .ringing, reason: "할 일 입력 없음 \(Int(idle))초")
            }

        default:
            break
        }

        sound.ensurePlaying()
        volume = sound.systemVolume
        record(at: now, bv: b, delta: delta, significant: significant, totalSteps: totalSteps)
    }

    /// 카메라는 켜졌는데 밝기가 들어오지 않는 경우를 찾는다. 다시 들어오면 산책 미션으로 돌아간다.
    private func watchCamera(hasBv: Bool, now: Date) {
        guard requiresWalk, isSceneActive, !hasBv else {
            noBvSince = nil
            if hasBv, isCameraStalled {
                isCameraStalled = false
                cameraProblem = nil
                AppLogger.shared.info("카메라 밝기 다시 읽힘", category: "machine")
            }
            return
        }
        let since = noBvSince ?? now
        noBvSince = since
        if cameraProblem == nil, now.timeIntervalSince(since) >= Self.cameraStallSec {
            isCameraStalled = true
            cameraProblem = "카메라에서 밝기를 읽지 못하고 있어요."
            AppLogger.shared.error("카메라 밝기 없음 \(Int(Self.cameraStallSec))초 · 산책 없이 끌 수 있음", category: "machine")
        }
    }

    /// 걷는다고 확인하기까지 걸린 시간도 실제로 걸은 시간이므로 누적에 더한다 (최대 WINDOW_SEC).
    /// 전환하기 전에 불러야 한다.
    private func creditDetectionTime(now: Date) {
        movingSeconds += min(max(now.timeIntervalSince(stateEnteredAt), 0), params.windowSec)
    }

    /// 렌즈를 가렸다 떼는 경우: 밝기 변화는 충분한데 걸음이 없다. 한 번만 남긴다.
    private func logStepBlockIfNeeded(brightnessOK: Bool, stepsOK: Bool) {
        if brightnessOK, !stepsOK {
            guard !stepBlockLogged else { return }
            stepBlockLogged = true
            AppLogger.shared.state(
                "밝기 변화 \(changesInWindow)회지만 걸음 \(stepsInWindow)/\(params.minSteps) · 이동 아님",
                category: "machine"
            )
            pendingEvents.append("steps-blocked")
        } else if !brightnessOK {
            stepBlockLogged = false
        }
    }

    private func resetWindow() {
        changeTimes = []
        lastChangeAt = nil
        stepSamples = []
        lastStepAt = nil
        lastGpsWalkAt = nil
        isGpsWalking = false
        LocationTracker.shared.resetWindow()
        changesInWindow = 0
        stepsInWindow = 0
        stillSeconds = 0
    }

    private func record(at now: Date, bv: Double?, delta: Double?, significant: Bool, totalSteps: Int) {
        recorder.write(RingRow(
            date: now,
            state: state.name,
            meanBv: bv,
            delta: delta,
            significant: significant,
            changesInWindow: changesInWindow,
            stillSeconds: stillSeconds,
            stepsTotal: totalSteps,
            stepsInWindow: stepsInWindow,
            movingSeconds: movingSeconds,
            graceLeft: state == .grace ? graceRemaining : nil,
            appState: Self.appState(),
            volume: volume,
            gpsWalking: isGpsWalking,
            gpsSpeed: LocationTracker.shared.speed,
            gpsDistance: hasGpsSignal ? LocationTracker.shared.distance(now: now) : nil,
            events: pendingEvents
        ))
        pendingEvents = []
    }

    // MARK: - 카메라 / 끝

    private func startCamera() async {
        guard isInSession, requiresWalk else { return }
        let granted: Bool
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            granted = true
        case .notDetermined:
            granted = await AVCaptureDevice.requestAccess(for: .video)
        default:
            granted = false
        }
        guard granted else {
            cameraProblem = "카메라 권한이 꺼져 있어 걷는지 알 수 없어요. 설정 > 산책 알람에서 카메라를 켜 주세요."
            AppLogger.shared.error("울림 중 카메라 권한 없음 · 이동 판정 불가", category: "machine")
            return
        }
        guard isInSession else { return }
        switch await meter.start() {
        case .started:
            cameraProblem = nil
            isCameraRunning = true
            AppLogger.shared.info("울림 카메라 켬", category: "machine")
        case .noCamera:
            cameraProblem = "후면 카메라를 찾지 못했어요."
            AppLogger.shared.error("울림 중 후면 카메라 없음", category: "machine")
        case .configurationFailed(let message):
            cameraProblem = "카메라를 켜지 못했어요. \(message)"
            AppLogger.shared.error("울림 카메라 설정 실패 · \(message)", category: "machine")
        }
    }

    private func endSession(at now: Date) {
        tickTask?.cancel()
        tickTask = nil
        record(at: now, bv: nil, delta: nil, significant: false, totalSteps: StepCounter.shared.steps)
        recorder.end()
        meter.stop()
        isCameraRunning = false
        sound.stop()
        let steps = StepCounter.shared.steps
        StepCounter.shared.stop()
        LocationTracker.shared.stop()
        UIApplication.shared.isIdleTimerDisabled = false
        let total = now.timeIntervalSince(startedAt ?? now)
        AppLogger.shared.info(
            "울림 세션 끝 · 누적 이동 \(Self.clock(movingSeconds)) · 전체 \(Self.clock(total)) · 걸음 \(steps)",
            category: "machine"
        )
        AlarmScheduler.shared.finishSession()
    }

    // MARK: - 공통

    /// `9:05` 형태.
    static func clock(_ seconds: Double) -> String {
        let s = max(Int(seconds), 0)
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private static func appState() -> String {
        switch UIApplication.shared.applicationState {
        case .active: "active"
        case .inactive: "inactive"
        case .background: "background"
        @unknown default: "unknown"
        }
    }
}
