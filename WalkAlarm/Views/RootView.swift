import SwiftUI

/// 알람 / 측정 / 디버그 탭. 울림 세션 중에는 울림 화면이 전체를 덮는다.
struct RootView: View {

    @Environment(\.scenePhase) private var scenePhase
    @State private var selection: Screen = .alarm
    @State private var machine = AlarmStateMachine.shared
    @State private var isRingingPresented = false

    private enum Screen: Hashable {
        case alarm, measure, debug
    }

    var body: some View {
        TabView(selection: $selection) {
            Tab("알람", systemImage: "alarm", value: Screen.alarm) {
                HomeView()
            }
            Tab("측정", systemImage: "sun.max", value: Screen.measure) {
                MeasureView()
            }
            Tab("디버그", systemImage: "waveform.path.ecg", value: Screen.debug) {
                DebugView()
            }
        }
        .fullScreenCover(isPresented: $isRingingPresented) {
            RingingView()
                .preferredColorScheme(.dark)
                .interactiveDismissDisabled()
        }
        .onChange(of: machine.isPresented, initial: true) { _, presented in
            isRingingPresented = presented
        }
        .task {
            AlarmScheduler.shared.start()
            AlarmScheduler.shared.requestSync()
            // 알람이 울릴 때 권한 창이 뜨지 않도록 미리 묻는다.
            StepCounter.shared.requestAuthorizationIfNeeded()
            LocationTracker.shared.requestAuthorizationIfNeeded()
            startPendingSessionIfNeeded()
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            AppLogger.shared.state("scenePhase = \(describe(phase))", category: "lifecycle")
            AlarmStateMachine.shared.scenePhaseChanged(phase)
            if phase == .active {
                // 설정 앱에서 권한을 바꾸고 돌아왔을 수 있다.
                AlarmScheduler.shared.refreshAuthorization()
                AlarmScheduler.shared.refreshAlarms()
                StepCounter.shared.refreshStatus()
                LocationTracker.shared.refreshStatus()
                startPendingSessionIfNeeded()
                // 연쇄 알람 시간대가 지났으면 다음 알람 시각 것으로 넘긴다.
                AlarmScheduler.shared.requestSync()
            }
        }
    }

    /// 시스템 알람을 "미션 시작" 없이 끈 뒤 앱을 열었어도, 연쇄 알람 시간대면 울림 세션을 시작한다.
    private func startPendingSessionIfNeeded() {
        if machine.state == .idle, AlarmScheduler.shared.hasUnfinishedSession {
            machine.start(reason: "끝내지 않은 울림 다시 시작")
            return
        }
        guard machine.state == .idle,
              let base = AlarmScheduler.shared.pendingSessionBase else { return }
        AlarmStateMachine.shared.start(
            reason: "연쇄 알람 시간대에 앱 열림 · 기준 \(AlarmScheduler.dayStamp(base))"
        )
    }

    private func describe(_ phase: ScenePhase) -> String {
        switch phase {
        case .active: "active"
        case .inactive: "inactive"
        case .background: "background"
        @unknown default: "unknown"
        }
    }
}

#Preview {
    RootView()
        .preferredColorScheme(.dark)
}
