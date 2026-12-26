import SwiftUI

/// 비상 종료 화면. 이유를 고르고 문장을 그대로 적으면 알람이 꺼진다. 적는 동안에도 알람 상태는 바뀌지 않는다.
struct EmergencyExitView: View {

    let onCancel: () -> Void

    @State private var machine = AlarmStateMachine.shared
    @State private var reason: EmergencyExitLog.Reason?
    @State private var text = ""
    @FocusState private var isFocused: Bool

    private var canStop: Bool {
        reason != nil && EmergencyExitLog.matches(text)
    }

    var body: some View {
        ZStack {
            Theme.night.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("비상 종료")
                        .font(Theme.display(38))
                        .foregroundStyle(Theme.ink)
                    Text("이유를 고르고 아래 문장을 그대로 적으면 오늘 알람이 모두 꺼져요. 쓴 횟수는 알람 화면에 남아요.")
                        .font(Theme.label)
                        .foregroundStyle(Theme.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        ForEach(EmergencyExitLog.Reason.allCases) { item in
                            reasonButton(item)
                        }
                    }

                    Text(EmergencyExitLog.sentence)
                        .font(Theme.title)
                        .foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)

                    TextField(
                        "위 문장 그대로 적기",
                        text: $text,
                        prompt: Text("위 문장 그대로 적기").foregroundStyle(Theme.inkSoft)
                    )
                    .font(Theme.body)
                    .foregroundStyle(Theme.ink)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($isFocused)
                    .padding(16)
                    .background(.white.opacity(0.1), in: .rect(cornerRadius: 18))

                    Button {
                        stop()
                    } label: {
                        Text("알람 끄기")
                            .font(Theme.body)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.glass)
                    .foregroundStyle(canStop ? Theme.ink : Theme.inkSoft)
                    .disabled(!canStop)

                    Button {
                        isFocused = false
                        onCancel()
                    } label: {
                        Text("돌아가서 미션 하기")
                            .font(Theme.body)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.glass)
                    .foregroundStyle(Theme.ink)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 40)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private func reasonButton(_ item: EmergencyExitLog.Reason) -> some View {
        let isSelected = reason == item
        return Button {
            reason = item
        } label: {
            Text(item.text)
                .font(Theme.body)
                .foregroundStyle(isSelected ? Theme.night : Theme.ink)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(isSelected ? Theme.dawnWarm : Color.white.opacity(0.1), in: .rect(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func stop() {
        guard let reason else { return }
        isFocused = false
        machine.emergencyStop(reason: reason, text: text)
    }
}
