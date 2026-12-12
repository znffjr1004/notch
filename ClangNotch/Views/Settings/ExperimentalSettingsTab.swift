import AppKit
import SwiftUI

/// 설정 › 실험 기능: things that lean on another app's internals and may stop working after
/// that app updates, and try-outs like the 아이콘 모자. Each is off until turned on.
struct ExperimentalSettingsTab: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        Form {
            Section {
                SettingToggle(L("Codex 질문에 노치에서 답하기", "Answer Codex questions from the notch"),
                              L("Codex 앱과 터미널 Codex(Plan 모드)가 선택지로 물으면 노치에서 바로 답함. Codex 내부 연결을 써서 업데이트되면 안 될 수 있음",
                                "Answers multiple-choice questions from the Codex app and from Codex in a terminal (Plan mode). Uses Codex's internal connections, so an update may break it"),
                              isOn: $settings.experimentalCodexAppAnswers)
                    .disabled(!settings.showSourceCodex)
            } header: {
                Text("Codex")
            }

            Section {
                SettingToggle(L("Claude 다음 단계에 노치에서 답하기", "Answer Claude next steps from the notch"),
                              L("Claude 앱이 다음 단계 상자로 물으면 노치에서 버튼을 눌러 답함. Claude Code 훅으로 세션을 깨워 답을 전해서 앱에서 누른 것과 기록이 다름",
                                "Press the Claude app's next-step buttons from the notch. A Claude Code hook wakes the session with the answer, so the record differs from pressing in the app"),
                              isOn: $settings.experimentalClaudeNextStepAnswers)
                    .disabled(!settings.showSourceClaudeCode)
                    .onChange(of: settings.experimentalClaudeNextStepAnswers) { _, _ in
                        ClaudeCodeManager.shared.syncNextStepHook()
                    }
                SettingToggle(L("Claude 아이콘에 모자 씌우기", "Hats on the Claude icon"),
                              L("닫힌 노치 날개의 Claude 아이콘이 세션마다 하는 일에 따라 모자를 씀. 서브에이전트 1~2개는 실크해트, 3개 이상은 마법사 모자, 2분 넘게 이어지는 세션은 안전모, 서브에이전트 아이콘은 프로펠러 모자, Done은 왕관",
                                "Each Claude icon in the closed notch's wings wears a hat for what its session is doing: a top hat with one or two subagents, a wizard hat with three or more, a hard hat on a session past two minutes, a propeller cap on each subagent's icon, a crown on Done"),
                              isOn: $settings.experimentalClaudeIconHats)
                    .disabled(!settings.showSourceClaudeCode)
            } header: {
                Text("Claude Code")
            } footer: {
                Text(L("다른 앱의 내부 동작에 기대는 기능이라, 그 앱이 업데이트되면 안 될 수 있음.",
                       "These lean on other apps' internals and may stop working when those apps update."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}
