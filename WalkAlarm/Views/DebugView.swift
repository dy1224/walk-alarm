import SwiftUI

/// 디버그 화면.
///
/// 실행 중 콘솔을 볼 수 없으므로 이 화면이 유일한 관측 창구다.
/// 앱 정보, 울림 세션 테스트, 판정 파라미터(UserDefaults에 저장), AlarmKit 상태·연쇄 알람, 울림 기록 CSV, 로그.
struct DebugView: View {

    @State private var store = LogStore.shared
    @State private var scheduler = AlarmScheduler.shared
    @State private var machine = AlarmStateMachine.shared
    @State private var params = DetectionSettings.shared
    @State private var steps = StepCounter.shared
    @State private var isSchedulingTest = false
    @State private var isClearConfirmOpen = false
    @State private var isRingDeleteConfirmOpen = false
    @State private var ringFiles: [URL] = []
    @State private var fileSizeText = "-"

    private let logger = AppLogger.shared

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.nightBackground
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        appInfoCard
                        sessionCard
                        paramsCard
                        alarmCard
                        ringFilesCard
                        logCard
                        logFilesCard
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
                }
            }
            .navigationTitle("디버그")
            .toolbarTitleDisplayMode(.inline)
            .onAppear { refresh() }
            .onChange(of: machine.state) { refresh() }
        }
    }

    // MARK: - 앱 정보

    private var appInfoCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                cardTitle("앱 정보")
                InfoRow(label: "이름", value: AppInfo.displayName)
                InfoRow(label: "버전", value: AppInfo.versionLine)
                InfoRow(label: "번들 ID", value: AppInfo.bundleID, isMono: true)
                InfoRow(label: "iOS", value: AppInfo.systemVersion)
                InfoRow(label: "기기", value: AppInfo.deviceModel, isMono: true)
            }
        }
    }

    // MARK: - 알람

    private var alarmCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                cardTitle("알람 (AlarmKit)")
                InfoRow(label: "권한", value: scheduler.authorization.text)
                InfoRow(label: "예약된 알람", value: "\(scheduler.entries.count)개")

                if !scheduler.entries.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(scheduler.entries) { entry in
                            Text("\(entry.kind) · \(entry.scheduleText) · \(entry.stateText) · \(entry.id.uuidString.prefix(8))")
                                .font(Theme.mono)
                                .foregroundStyle(Theme.ink)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(12)
                    .background(Color.black.opacity(0.22), in: .rect(cornerRadius: 14))
                }

                if let error = scheduler.lastError {
                    Text(error)
                        .font(Theme.label)
                        .foregroundStyle(Theme.signal)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let chain = scheduler.dailyChain {
                    InfoRow(label: "연쇄 알람 (매일)", value: "\(chain.ids.count)개 · 기준 \(AlarmScheduler.dayStamp(chain.base))")
                }
                if let chain = scheduler.chains.first(where: \.isTest) {
                    InfoRow(label: "연쇄 알람 (테스트)", value: "\(chain.ids.count)개 · 기준 \(AlarmScheduler.dayStamp(chain.base))")
                }

                Text("테스트 알람을 예약한 뒤 화면을 잠그고 무음 스위치를 켜 두세요. 1분 뒤 시스템 알람이 울리고, 해제하지 않으면 2분마다 연쇄 알람 15개가 이어서 울립니다.")
                    .font(Theme.label)
                    .foregroundStyle(Theme.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(spacing: 10) {
                    Button {
                        isSchedulingTest = true
                        Task {
                            await scheduler.scheduleTest(after: 60)
                            isSchedulingTest = false
                            refresh()
                        }
                    } label: {
                        actionLabel("1분 뒤 알람 테스트 (+ 연쇄 15개)", systemImage: "alarm")
                    }
                    .buttonStyle(.glass)
                    .disabled(isSchedulingTest)

                    Button {
                        scheduler.cancelTests()
                        refresh()
                    } label: {
                        actionLabel("테스트 알람 모두 취소", systemImage: "xmark.circle")
                    }
                    .buttonStyle(.glass)
                    .disabled(!scheduler.hasTestAlarms)
                }
                .font(Theme.label)
                .foregroundStyle(Theme.ink)
            }
        }
    }

    // MARK: - 로그

    private var logCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 14) {
                cardTitle("로그")
                InfoRow(label: "이번 실행에서 남긴 줄", value: "\(store.totalCount)줄")
                InfoRow(label: "오늘 로그 파일 크기", value: fileSizeText)

                recentLines

                VStack(spacing: 10) {
                    NavigationLink {
                        LogViewerView()
                    } label: {
                        actionLabel("로그 전체 보기", systemImage: "list.bullet.rectangle")
                    }
                    .buttonStyle(.glass)

                    ShareLink(item: logger.currentFileURL) {
                        actionLabel("로그 파일 내보내기", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.glass)

                    Button {
                        logger.info("테스트 로그 · \(AppLogger.stamp(Date()))", category: "debug")
                        logger.warn("테스트 경고", category: "debug")
                        refresh()
                    } label: {
                        actionLabel("테스트 로그 남기기", systemImage: "plus.circle")
                    }
                    .buttonStyle(.glass)

                    Button {
                        isClearConfirmOpen = true
                    } label: {
                        actionLabel("로그 지우기", systemImage: "trash")
                    }
                    .buttonStyle(.glass)
                    .foregroundStyle(Theme.signal)
                }
                .font(Theme.label)
                .foregroundStyle(Theme.ink)
            }
        }
        .confirmationDialog("로그를 모두 지울까요?", isPresented: $isClearConfirmOpen, titleVisibility: .visible) {
            Button("지우기", role: .destructive) {
                logger.clearAll()
                refresh()
            }
            Button("그만두기", role: .cancel) {}
        } message: {
            Text("저장된 로그 파일과 화면에 보이는 기록이 함께 사라집니다.")
        }
    }

    private var recentLines: some View {
        VStack(alignment: .leading, spacing: 4) {
            if store.lines.isEmpty {
                Text("아직 로그가 없어요.")
                    .font(Theme.label)
                    .foregroundStyle(Theme.inkSoft)
            } else {
                ForEach(store.lines.suffix(8)) { line in
                    Text(line.display)
                        .font(Theme.mono)
                        .foregroundStyle(color(for: line.level))
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(12)
        .background(Color.black.opacity(0.22), in: .rect(cornerRadius: 14))
    }

    // MARK: - 로그 파일 목록

    private var logFilesCard: some View {
        let files = logger.allFileURLs()
        return GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                cardTitle("로그 파일")
                if files.isEmpty {
                    Text("아직 저장된 파일이 없어요.")
                        .font(Theme.label)
                        .foregroundStyle(Theme.inkSoft)
                } else {
                    ForEach(files, id: \.self) { url in
                        HStack(spacing: 12) {
                            Text(url.lastPathComponent)
                                .font(Theme.mono)
                                .foregroundStyle(Theme.ink)
                            Spacer(minLength: 8)
                            ShareLink(item: url) {
                                Image(systemName: "square.and.arrow.up")
                            }
                            .foregroundStyle(Theme.dawnCool)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 울림 세션

    private var sessionCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                cardTitle("울림 세션")
                InfoRow(label: "상태", value: machine.state.name, isMono: true)
                if let started = machine.startedAt {
                    InfoRow(label: "마지막 시작", value: "\(AppLogger.stamp(started).prefix(8)) · \(machine.reason)")
                    InfoRow(label: "누적 이동", value: AlarmStateMachine.clock(machine.movingSeconds))
                }
                InfoRow(label: "걸음 수 권한", value: steps.status.text)
                InfoRow(label: "위치 권한 (GPS)", value: LocationTracker.shared.status.text)
                if !steps.isUsable {
                    Text("걸음 수를 쓸 수 없으면 밝기 쪽은 걸음 없이 판정해요. 울림 화면에도 표시돼요.")
                        .font(Theme.label)
                        .foregroundStyle(Theme.dawnWarm)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text("알람 없이 바로 울림 화면을 띄워 판정을 시험해요. 끄려면 UNLOCK_SEC만큼 걸어야 하니, 빨리 보려면 아래에서 UNLOCK_SEC를 줄여 두세요. 연쇄 알람은 없지만, 앱을 강제로 끄면 30초 안에 다시 울려요.")
                    .font(Theme.label)
                    .foregroundStyle(Theme.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    machine.start(reason: "디버그 테스트")
                } label: {
                    actionLabel("지금 울림 시작 (테스트)", systemImage: "bell.and.waves.left.and.right")
                }
                .buttonStyle(.glass)
                .font(Theme.label)
                .foregroundStyle(Theme.ink)
                .disabled(machine.state != .idle)
            }
        }
    }

    // MARK: - 판정 파라미터

    private var paramsCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                cardTitle("판정 파라미터")
                doubleStepper("DELTA_BV", "한 번의 변화로 인정할 밝기 차", value: $params.values.deltaBv,
                              range: 0.1...3.0, step: 0.1, format: "%.1f Bv")
                doubleStepper("WINDOW_SEC", "변화·걸음을 세는 구간", value: $params.values.windowSec,
                              range: 3...30, step: 1, format: "%.0f초")
                intStepper("MIN_CHANGES", "이동으로 볼 최소 변화 횟수", value: $params.values.minChanges,
                           range: 1...10, unit: "회")
                intStepper("MIN_STEPS", "같은 구간의 최소 걸음 증가", value: $params.values.minSteps,
                           range: 0...30, unit: "걸음")
                doubleStepper("STILL_SEC", "다시 울리기까지 무변화 시간", value: $params.values.stillSec,
                              range: 5...60, step: 1, format: "%.0f초")
                doubleStepper("TAP_GRACE_SEC", "멈춤 버튼으로 소리를 미루는 시간", value: $params.values.tapGraceSec,
                              range: 10...300, step: 10, format: "%.0f초")
                doubleStepper("UNLOCK_SEC", "도착했어요가 켜지는 누적 이동", value: $params.values.unlockSec,
                              range: 30...3600, step: 30, format: "%.0f초")

                Text("바꾸면 바로 저장되고 로그에 남아요. 울리는 중에도 다음 1초 판정부터 적용돼요.")
                    .font(Theme.label)
                    .foregroundStyle(Theme.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    params.reset()
                } label: {
                    actionLabel("기본값으로 (0.7 · 10 · 3 · 5 · 15 · 60 · 600)", systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(.glass)
                .font(Theme.label)
                .foregroundStyle(Theme.ink)
                .disabled(params.isDefault)
            }
        }
    }

    private func doubleStepper(
        _ name: String,
        _ meaning: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        format: String
    ) -> some View {
        Stepper(value: value, in: range, step: step) {
            stepperLabel(name, meaning, String(format: format, value.wrappedValue))
        }
    }

    private func intStepper(
        _ name: String,
        _ meaning: String,
        value: Binding<Int>,
        range: ClosedRange<Int>,
        unit: String
    ) -> some View {
        Stepper(value: value, in: range) {
            stepperLabel(name, meaning, "\(value.wrappedValue)\(unit)")
        }
    }

    private func stepperLabel(_ name: String, _ meaning: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(name)
                    .font(Theme.mono)
                    .foregroundStyle(Theme.dawnCool)
                Text(value)
                    .font(Theme.label)
                    .foregroundStyle(Theme.ink)
                    .monospacedDigit()
            }
            Text(meaning)
                .font(Theme.label)
                .foregroundStyle(Theme.inkSoft)
        }
    }

    // MARK: - 울림 기록 CSV

    private var ringFilesCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                cardTitle("울림 기록 (CSV)")
                if ringFiles.isEmpty {
                    Text("아직 울림 기록이 없어요.")
                        .font(Theme.label)
                        .foregroundStyle(Theme.inkSoft)
                } else {
                    ForEach(ringFiles.prefix(8), id: \.self) { url in
                        HStack(spacing: 12) {
                            Text(url.lastPathComponent)
                                .font(Theme.mono)
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 8)
                            ShareLink(item: url) {
                                Image(systemName: "square.and.arrow.up")
                            }
                            .foregroundStyle(Theme.dawnCool)
                        }
                    }
                    Button {
                        isRingDeleteConfirmOpen = true
                    } label: {
                        actionLabel("울림 기록 모두 지우기", systemImage: "trash")
                    }
                    .buttonStyle(.glass)
                    .font(Theme.label)
                    .foregroundStyle(Theme.signal)
                    .disabled(machine.isInSession)
                }
                Text("울림 세션마다 1초 한 줄: 상태, Bv, 변화 횟수, 걸음, 누적 이동, 유예, 앱 상태, 볼륨, 사건(전환·멈춤 버튼·앱 이탈), GPS 속력·거리.")
                    .font(Theme.label)
                    .foregroundStyle(Theme.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .confirmationDialog("울림 기록을 모두 지울까요?", isPresented: $isRingDeleteConfirmOpen, titleVisibility: .visible) {
            Button("지우기", role: .destructive) {
                RingRecorder.deleteAll()
                AppLogger.shared.info("울림 기록 CSV 모두 삭제", category: "machine")
                refresh()
            }
            Button("그만두기", role: .cancel) {}
        }
    }

    // MARK: - 공통

    private func cardTitle(_ text: String) -> some View {
        Text(text)
            .font(Theme.body)
            .foregroundStyle(Theme.ink)
    }

    private func actionLabel(_ text: String, systemImage: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
            Text(text)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }

    private func color(for level: AppLogger.Level) -> Color {
        switch level {
        case .error: Theme.signal
        case .warn: Theme.dawnWarm
        case .state: Theme.dawnCool
        case .debug: Theme.inkSoft
        case .info: Theme.ink.opacity(0.85)
        }
    }

    private func refresh() {
        fileSizeText = logger.currentFileSizeText()
        ringFiles = RingRecorder.allFiles()
        scheduler.refreshAlarms()
        steps.refreshStatus()
    }
}

#Preview {
    DebugView()
        .preferredColorScheme(.dark)
}
