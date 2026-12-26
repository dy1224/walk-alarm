import SwiftUI

/// 울림 화면. 울림 세션(RINGING·MOVING·GRACE·WRITING·DISMISSED) 동안 전체 화면을 덮는다.
///
/// 흐린 카메라 프리뷰 위에 Night → Dawn 그라데이션을 깔고, 누적 이동 시간 비율만큼 밝힌다.
/// 가운데는 남은 시간(New York 세리프)과 실시간 Bv로 출렁이는 빛의 선.
/// "30초 멈춤" 버튼을 누르면 GRACE(잠깐 멈춤)로 들어간다. 화면을 두드리는 것으로는 멈추지 않는다.
struct RingingView: View {

    @State private var machine = AlarmStateMachine.shared
    @State private var params = DetectionSettings.shared
    @State private var steps = StepCounter.shared
    @State private var location = LocationTracker.shared
    @State private var isEmergencyOpen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL

    var body: some View {
        let progress = displayedProgress
        let fg = progress >= 0.7 ? Theme.night : Theme.ink

        ZStack {
            backdrop(progress)

            VStack(spacing: 0) {
                statusCard(fg)
                    .padding(.horizontal, 20)
                    .padding(.top, 12)

                Spacer(minLength: 12)

                timeBlock(fg)
                    .padding(.horizontal, 24)

                LightLine(samples: machine.recentBv, mode: lineMode, reduceMotion: reduceMotion)
                    .frame(height: 110)

                Spacer(minLength: 12)

                VStack(spacing: 14) {
                    hint(fg)
                    if machine.requiresWalk {
                        pauseButton(fg)
                    }
                    arriveButton
                    readout(fg)
                    emergencyButton(fg)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }

            if isEmergencyOpen, machine.state == .ringing || machine.state == .moving || machine.state == .grace {
                EmergencyExitView { isEmergencyOpen = false }
            }

            if machine.state == .writing {
                WritingView()
            }

            if machine.state == .dismissed {
                DawnBloom(
                    movingSeconds: machine.requiresWalk ? machine.movingSeconds : nil,
                    task: machine.endedByEmergency ? nil : DailyTaskStore.shared.todayText,
                    isEmergency: machine.endedByEmergency,
                    file: machine.sessionFile,
                    reduceMotion: reduceMotion
                ) {
                    machine.close()
                }
            }
        }
        .sensoryFeedback(trigger: machine.state) { old, new in
            Self.haptic(from: old, to: new)
        }
    }

    // MARK: - 배경

    /// "동작 줄이기"가 켜져 있으면 배경을 10% 단위로만 바꿔 정지 화면처럼 보이게 한다.
    private var displayedProgress: Double {
        let p = machine.progress
        return reduceMotion ? (p * 10).rounded(.down) / 10 : p
    }

    private func backdrop(_ progress: Double) -> some View {
        ZStack {
            Theme.night
            if machine.isCameraRunning {
                CameraPreview(session: machine.previewSession)
                    .blur(radius: 36)
                    .opacity(0.55)
            }
            Theme.background(progress: progress)
                .opacity(0.82)
        }
        .ignoresSafeArea()
    }

    private var lineMode: LightLine.Mode {
        switch machine.state {
        case .moving: .flowing
        case .ringing: .alert
        default: .calm
        }
    }

    // MARK: - 상태

    private func statusCard(_ fg: Color) -> some View {
        GlassCard(cornerRadius: 22, padding: 16) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(machine.state == .ringing ? Theme.signal : (machine.state == .moving ? Theme.dawnWarm : Theme.dawnCool))
                        .frame(width: 8, height: 8)
                    Text(stateTitle)
                        .font(Theme.body)
                        .foregroundStyle(fg)
                }
                Text(stateSubtitle)
                    .font(Theme.label)
                    .foregroundStyle(fg.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)

                ForEach(warnings, id: \.self) { text in
                    Label(text, systemImage: "exclamationmark.circle")
                        .font(Theme.label)
                        .foregroundStyle(Theme.signal)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if machine.cameraProblem != nil {
                    Button("설정 열기") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            openURL(url)
                        }
                    }
                    .buttonStyle(.glass)
                    .font(Theme.label)
                    .foregroundStyle(fg)
                }
            }
        }
    }

    private var stateTitle: String {
        switch machine.state {
        case .writing: "할 일 적는 중"
        case .ringing: "울리는 중"
        case .moving: "걷는 중"
        case .grace: "잠깐 멈춤"
        case .dismissed: "도착"
        case .idle: ""
        }
    }

    private var stateSubtitle: String {
        let v = params.values
        switch machine.state {
        case .ringing where machine.canArrive:
            return "오늘 꼭 할 일 하나를 적으면 알람이 꺼져요."
        case .ringing:
            return "걸으면 소리가 멈춰요. GPS 이동이나 주변 밝기 변화 중 하나만 잡히면 돼요. 카메라가 바깥을 보게 들어 주세요."
        case .moving:
            return "멈춰 서면 \(Int(v.stillSec))초 뒤 다시 울려요."
        case .grace:
            return "\(Int(machine.graceRemaining.rounded(.up)))초 뒤 다시 울려요. 걸으면 바로 이어져요."
        default:
            return ""
        }
    }

    private var warnings: [String] {
        var out: [String] = []
        if let problem = machine.cameraProblem {
            out.append(problem)
            out.append(machine.isWalkBlocked
                ? "GPS도 쓸 수 없어 산책 없이 할 일만 적고 끌 수 있어요."
                : "대신 GPS로 걷는지 확인해요. 밖으로 나가 주세요.")
        }
        if machine.requiresWalk, !location.isUsable, machine.cameraProblem == nil {
            out.append("GPS를 쓸 수 없어(\(location.status.text)) 밝기 변화로만 판정해요.")
        }
        if machine.requiresWalk, !machine.stepsRequired {
            switch steps.status {
            case .notDetermined:
                out.append("걸음 수 권한을 아직 받지 못해 밝기 쪽은 걸음 없이 판정해요.")
            default:
                out.append("걸음 수를 쓸 수 없어(\(steps.status.text)) 밝기 쪽은 걸음 없이 판정해요.")
            }
        }
        if machine.volume < 0.3 {
            out.append("볼륨이 낮아요(\(Int(machine.volume * 100))%). 옆 버튼으로 올려 주세요.")
        }
        return out
    }

    // MARK: - 남은 시간

    @ViewBuilder
    private func timeBlock(_ fg: Color) -> some View {
        if machine.requiresWalk {
            walkTimeBlock(fg)
        } else {
            Text("오늘 꼭 할 일은?")
                .font(Theme.display(44))
                .foregroundStyle(fg)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
    }

    private func walkTimeBlock(_ fg: Color) -> some View {
        VStack(spacing: 6) {
            Text(AlarmStateMachine.clock(machine.remainingSeconds.rounded(.up)))
                .font(Theme.display(104))
                .monospacedDigit()
                .foregroundStyle(fg)
                .contentTransition(reduceMotion ? .identity : .numericText(countsDown: true))
                .animation(reduceMotion ? nil : .default, value: Int(machine.remainingSeconds))
            Text(machine.isUnlocked ? "다 걸었어요" : "남은 산책 시간")
                .font(Theme.label)
                .foregroundStyle(fg.opacity(0.7))
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    // MARK: - 아래

    /// "잠깐 멈춤" 안내 한 줄. GRACE 중에는 남은 유예 시간.
    private func hint(_ fg: Color) -> some View {
        let text: String
        if !machine.requiresWalk {
            text = "적는 동안에는 소리가 멈춰요"
        } else if machine.state == .grace {
            text = "잠깐 멈춤 · \(Int(machine.graceRemaining.rounded(.up)))초 남음 · 걸으면 바로 다시 쌓여요"
        } else {
            text = "엘리베이터나 신호등에서는 멈춤을 누르세요 · 서 있는 시간은 쌓이지 않아요"
        }
        return Text(text)
            .font(Theme.label)
            .foregroundStyle(fg.opacity(0.75))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
    }

    private func pauseButton(_ fg: Color) -> some View {
        let isPaused = machine.state == .grace
        return Button {
            machine.pause()
        } label: {
            Label(
                isPaused
                    ? "\(Int(machine.graceRemaining.rounded(.up)))초 뒤 다시 울림"
                    : "\(Int(params.values.tapGraceSec))초 멈춤",
                systemImage: "pause.fill"
            )
            .font(Theme.body)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
        }
        .buttonStyle(.glass)
        .foregroundStyle(isPaused ? fg.opacity(0.5) : fg)
        .disabled(isPaused)
    }

    private var arriveButton: some View {
        Button {
            machine.arrive()
        } label: {
            VStack(spacing: 3) {
                Text(machine.requiresWalk && !machine.hasArrived && !machine.isWalkBlocked ? "도착했어요" : "할 일 적기")
                    .font(Theme.body)
                Text(arriveCaption)
                    .font(Theme.label)
                    .opacity(0.75)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
        }
        .buttonStyle(.glass)
        .tint(machine.canArrive ? Theme.dawnWarm : nil)
        .foregroundStyle(machine.canArrive ? Theme.night : Theme.ink.opacity(0.6))
        .disabled(!machine.canArrive)
    }

    private var arriveCaption: String {
        if machine.canArrive {
            return "오늘 꼭 할 일 하나를 적으면 꺼져요"
        }
        if !machine.isUnlocked {
            return "\(AlarmStateMachine.clock(machine.remainingSeconds.rounded(.up))) 더 걸으면 눌러져요"
        }
        if machine.state == .ringing {
            return "걸으면서 누르거나, 멈춤을 누른 뒤 눌러 주세요"
        }
        return ""
    }

    /// 판정 근거를 작게. 실기기 테스트 때 화면만 보고 확인할 수 있게 한다.
    @ViewBuilder
    private func readout(_ fg: Color) -> some View {
        if machine.requiresWalk {
            walkReadout(fg)
        }
    }

    private func walkReadout(_ fg: Color) -> some View {
        let v = params.values
        let bv = machine.currentBv.map { String(format: "%.1f", $0) } ?? "–"
        let stepText = machine.stepsRequired ? "\(machine.stepsInWindow)/\(v.minSteps)" : "끔"
        return VStack(spacing: 6) {
            HStack(spacing: 18) {
                Label("밝기 변화 \(machine.changesInWindow)/\(v.minChanges)", systemImage: "sun.max")
                Label("걸음 \(stepText)", systemImage: "figure.walk")
            }
            .font(Theme.label)
            .foregroundStyle(fg.opacity(0.85))
            Label("또는 GPS · \(gpsText)", systemImage: "location")
                .font(Theme.label)
                .foregroundStyle(fg.opacity(0.85))
            Text("밝기 \(bv) · 무변화 \(Int(machine.stillSeconds))초 · 누적 \(AlarmStateMachine.clock(machine.movingSeconds))")
                .font(Theme.mono)
                .foregroundStyle(fg.opacity(0.55))
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }

    private var gpsText: String {
        guard location.isUsable else { return location.status.text }
        if machine.isGpsWalking { return "걷는 중" }
        return machine.hasGpsSignal ? "움직임 없음" : "신호 약함"
    }

    private func emergencyButton(_ fg: Color) -> some View {
        Button {
            isEmergencyOpen = true
        } label: {
            Text("비상 종료")
                .font(Theme.label)
                .underline()
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(fg.opacity(0.6))
    }

    // MARK: - 햅틱

    nonisolated private static func haptic(
        from old: AlarmStateMachine.State,
        to new: AlarmStateMachine.State
    ) -> SensoryFeedback? {
        switch (old, new) {
        case (_, .moving):
            return .impact(weight: .light)
        case (.moving, .ringing), (.grace, .ringing), (.writing, .ringing):
            // 가장 강한 알림 햅틱.
            return .error
        case (_, .grace), (_, .writing):
            return .impact(weight: .light)
        case (_, .dismissed):
            return .success
        default:
            return nil
        }
    }
}

/// 해제 성공: Dawn이 "도착했어요" 버튼 자리에서 화면 전체로 번진다.
private struct DawnBloom: View {

    /// 산책 없는 미션이면 nil.
    let movingSeconds: Double?
    let task: String?
    let isEmergency: Bool
    let file: URL?
    let reduceMotion: Bool
    let onClose: () -> Void

    @State private var spread = false

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let diameter = hypot(w, h) * 2.2

            ZStack {
                Theme.background(progress: 1)
                    .mask {
                        Circle()
                            .frame(width: diameter, height: diameter)
                            .scaleEffect(spread || reduceMotion ? 1 : 0.02)
                            .position(x: w / 2, y: h * 0.86)
                    }
                    .opacity(reduceMotion && !spread ? 0 : 1)

                VStack(spacing: 14) {
                    Spacer()
                    Text(isEmergency ? "알람을 껐어요" : "좋은 아침이에요")
                        .font(Theme.display(44))
                        .foregroundStyle(Theme.night)
                    if let task {
                        Text("오늘 꼭 할 일")
                            .font(Theme.label)
                            .foregroundStyle(Theme.night.opacity(0.7))
                        Text(task)
                            .font(.title3)
                            .foregroundStyle(Theme.night)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    }
                    if isEmergency {
                        Text("오늘 남은 알람도 모두 껐어요")
                            .font(Theme.body)
                            .foregroundStyle(Theme.night.opacity(0.7))
                    } else if let movingSeconds {
                        Text("오늘 \(AlarmStateMachine.clock(movingSeconds)) 걸었어요")
                            .font(Theme.body)
                            .foregroundStyle(Theme.night.opacity(0.7))
                    }
                    Spacer()
                    VStack(spacing: 10) {
                        if let file {
                            ShareLink(item: file) {
                                Label("이번 울림 기록 (CSV)", systemImage: "square.and.arrow.up")
                                    .font(Theme.label)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                            }
                            .buttonStyle(.glass)
                            .foregroundStyle(Theme.night)
                        }
                        Button {
                            onClose()
                        } label: {
                            Text("닫기")
                                .font(Theme.body)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.glass)
                        .foregroundStyle(Theme.night)
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 44)
                }
                .padding(.top, 60)
                .opacity(spread ? 1 : 0)
            }
        }
        .ignoresSafeArea()
        .onAppear {
            withAnimation(reduceMotion ? .easeOut(duration: 0.4) : .easeInOut(duration: 1.6)) {
                spread = true
            }
        }
    }
}

#Preview {
    RingingView()
        .preferredColorScheme(.dark)
}
