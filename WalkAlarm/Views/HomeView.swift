import SwiftUI

/// 알람 설정 화면.
///
/// Night 배경 위에 큰 세리프 시각 하나. 알람은 하나만 두고 시각과 켜기/끄기만 고른다.
struct HomeView: View {

    @State private var settings = AlarmSettings.shared
    @State private var scheduler = AlarmScheduler.shared
    @State private var params = DetectionSettings.shared
    @State private var mission = MissionSettings.shared
    @State private var tasks = DailyTaskStore.shared
    @State private var emergency = EmergencyExitLog.shared
    @State private var isPickerOpen = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        ZStack {
            Theme.nightBackground
                .ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    header
                    timeDisplay
                    if let task = tasks.todayText {
                        taskCard(task)
                    }
                    enableCard
                    walkCard
                    if let started = scheduler.lastMissionStart {
                        missionCard(started)
                    }
                    statusCard
                    if !emergency.entriesThisMonth(now: Date()).isEmpty {
                        emergencyCard
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 28)
            }
        }
        .sheet(isPresented: $isPickerOpen) {
            TimePickerSheet(settings: settings)
        }
        .onChange(of: settings.isEnabled) { scheduler.requestSync() }
        .onChange(of: settings.timeText) { scheduler.requestSync() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("산책 알람")
                .font(Theme.title)
                .foregroundStyle(Theme.ink)
            Text(mission.requiresWalk ? "걷고, 오늘 할 일을 적어야 꺼지는 알람" : "오늘 할 일을 적어야 꺼지는 알람")
                .font(Theme.label)
                .foregroundStyle(Theme.inkSoft)
        }
    }

    private var timeDisplay: some View {
        Button {
            isPickerOpen = true
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                Text(settings.timeText)
                    .font(Theme.display(84))
                    .foregroundStyle(Theme.ink)
                Text(subtitle)
                    .font(Theme.label)
                    .foregroundStyle(Theme.inkSoft)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("알람 시각 \(settings.timeText), 눌러서 바꾸기")
    }

    private var enableCard: some View {
        GlassCard {
            Toggle(isOn: $settings.isEnabled) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("알람 켜기")
                        .font(Theme.body)
                        .foregroundStyle(Theme.ink)
                    Text("매일 \(settings.timeText)")
                        .font(Theme.label)
                        .foregroundStyle(Theme.inkSoft)
                }
            }
            .tint(Theme.dawnWarm)
        }
    }

    private func taskCard(_ task: String) -> some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 6) {
                Text("오늘 꼭 할 일")
                    .font(Theme.label)
                    .foregroundStyle(Theme.inkSoft)
                Text(task)
                    .font(Theme.title)
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var emergencyCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 6) {
                Text("이번 달 비상 종료 \(emergency.entriesThisMonth(now: Date()).count)번")
                    .font(Theme.body)
                    .foregroundStyle(Theme.dawnWarm)
                Text(emergency.breakdown(now: Date()))
                    .font(Theme.label)
                    .foregroundStyle(Theme.inkSoft)
            }
        }
    }

    private var walkCard: some View {
        GlassCard {
            Toggle(isOn: Binding(
                get: { mission.requiresWalk },
                set: { mission.setRequiresWalk($0) }
            )) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("산책하고 적기")
                        .font(Theme.body)
                        .foregroundStyle(Theme.ink)
                    Text(mission.requiresWalk ? "\(unlockText) 걸은 뒤 할 일을 적어요" : "걷지 않고 할 일만 적어요")
                        .font(Theme.label)
                        .foregroundStyle(Theme.inkSoft)
                }
            }
            .tint(Theme.dawnWarm)
        }
    }

    private var subtitle: String {
        guard settings.isEnabled else { return "알람이 꺼져 있어요" }
        guard scheduler.isDailyScheduled else { return "아직 예약되지 않았어요" }
        return settings.timeUntilNextText
    }

    /// 예: `10분`, `1분 30초`
    private var unlockText: String {
        let s = Int(params.values.unlockSec)
        if s % 60 == 0 { return "\(s / 60)분" }
        if s < 60 { return "\(s)초" }
        return "\(s / 60)분 \(s % 60)초"
    }

    private func missionCard(_ started: Date) -> some View {
        GlassCard(cornerRadius: 20, padding: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text("미션 시작으로 열렸어요")
                    .font(Theme.body)
                    .foregroundStyle(Theme.ink)
                Text("\(AppLogger.stamp(started).prefix(8))에 알람 화면의 미션 시작 버튼을 눌러 울림을 시작했어요.")
                    .font(Theme.label)
                    .foregroundStyle(Theme.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 예약 상태. 권한이 꺼져 있거나 예약에 실패했으면 이유와 고치는 방법을 말한다.
    @ViewBuilder
    private var statusCard: some View {
        if scheduler.authorization == .denied {
            GlassCard(cornerRadius: 20, padding: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("알람 권한이 꺼져 있어요")
                        .font(Theme.body)
                        .foregroundStyle(Theme.signal)
                    Text("권한이 없으면 정해진 시각에 알람을 울릴 수 없어요. 설정 > 산책 알람 > 알람에서 켜 주세요.")
                        .font(Theme.label)
                        .foregroundStyle(Theme.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("설정 열기") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            openURL(url)
                        }
                    }
                    .buttonStyle(.glass)
                    .font(Theme.label)
                    .foregroundStyle(Theme.ink)
                }
            }
        } else if let error = scheduler.lastError {
            GlassCard(cornerRadius: 20, padding: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("알람을 예약하지 못했어요")
                        .font(Theme.body)
                        .foregroundStyle(Theme.signal)
                    Text(error)
                        .font(Theme.label)
                        .foregroundStyle(Theme.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("디버그 화면에서 로그를 내보내 보내 주세요.")
                        .font(Theme.label)
                        .foregroundStyle(Theme.inkSoft)
                }
            }
        } else {
            GlassCard(cornerRadius: 20, padding: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(mission.requiresWalk ? "걷고 적어야 꺼져요" : "적어야 꺼져요")
                        .font(Theme.body)
                        .foregroundStyle(Theme.ink)
                    Text(mission.requiresWalk
                         ? "알람이 울리면 폰을 들고 밖으로 나가세요. GPS 이동이나 카메라로 읽은 밝기 변화(+ 걸음) 중 하나만 잡히면 산책으로 봐요. 걷는 동안만 소리가 멈추고, 모두 \(unlockText) 걸으면 '도착했어요'를 누르고 오늘 꼭 할 일 하나를 적어 끌 수 있어요."
                         : "알람이 울리면 오늘 꼭 할 일 하나를 적어 끌 수 있어요. 적는 동안에는 소리가 멈춰요.")
                        .font(Theme.label)
                        .foregroundStyle(Theme.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                    if settings.isEnabled, let chain = scheduler.dailyChain {
                        Text("연쇄 알람 \(chain.ids.count)개 · \(AlarmScheduler.dayStamp(chain.base.addingTimeInterval(AlarmScheduler.chainInterval)))부터 2분마다")
                            .font(Theme.label)
                            .foregroundStyle(Theme.dawnCool)
                    }
                }
            }
        }
    }
}

/// 시각 고르기. 시트 안에서만 휠을 쓰고, 본 화면은 큰 시각 하나로 조용히 둔다.
private struct TimePickerSheet: View {

    let settings: AlarmSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Theme.nightBackground.ignoresSafeArea()

            VStack(spacing: 24) {
                Text("알람 시각")
                    .font(Theme.title)
                    .foregroundStyle(Theme.ink)
                    .padding(.top, 28)

                DatePicker(
                    "알람 시각",
                    selection: Binding(
                        get: { settings.alarmDate },
                        set: { settings.alarmDate = $0 }
                    ),
                    displayedComponents: .hourAndMinute
                )
                .datePickerStyle(.wheel)
                .labelsHidden()

                Button("알람 저장") {
                    AppLogger.shared.info("알람 저장 · \(settings.timeText)", category: "settings")
                    dismiss()
                }
                .buttonStyle(.glass)
                .font(Theme.body)
                .foregroundStyle(Theme.ink)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .presentationDetents([.height(380)])
    }
}

#Preview {
    HomeView()
        .preferredColorScheme(.dark)
}
