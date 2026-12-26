import SwiftUI

/// 알람을 끄는 마지막 단계. "오늘 꼭 할 일" 하나를 적어야 알람이 꺼진다.
///
/// 적는 동안에는 소리가 멈춘다. 입력 없이 제한 시간이 지나거나 앱을 벗어나면 다시 울린다.
struct WritingView: View {

    @State private var machine = AlarmStateMachine.shared
    @State private var problem: String?
    @FocusState private var isFocused: Bool

    var body: some View {
        ZStack {
            Theme.background(progress: 1)
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 18) {
                Text("오늘 꼭 할 일 하나")
                    .font(Theme.display(38))
                    .foregroundStyle(Theme.night)
                    .minimumScaleFactor(0.7)
                    .padding(.top, 48)

                TextField(
                    "오늘 꼭 할 일",
                    text: Binding(
                        get: { machine.draft },
                        set: { text in
                            machine.updateDraft(text)
                            problem = nil
                        }
                    ),
                    prompt: Text("예: 보고서 초안 끝내기").foregroundStyle(Theme.night.opacity(0.45))
                )
                .font(.title3)
                .foregroundStyle(Theme.night)
                .tint(Theme.night)
                .focused($isFocused)
                .submitLabel(.done)
                .onSubmit { submit() }
                .padding(16)
                .background(.white.opacity(0.45), in: .rect(cornerRadius: 18))

                Text(problem ?? "\(Int(machine.writingRemaining.rounded(.up)))초 동안 입력이 없으면 다시 울려요.")
                    .font(Theme.label)
                    .foregroundStyle(Theme.night.opacity(problem == nil ? 0.7 : 1))
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    submit()
                } label: {
                    Text("적고 알람 끄기")
                        .font(Theme.body)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.glass)
                .foregroundStyle(Theme.night)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 24)
        }
        .onAppear { isFocused = true }
    }

    private func submit() {
        problem = machine.submitTask()
        if problem == nil {
            isFocused = false
        } else {
            isFocused = true
        }
    }
}
