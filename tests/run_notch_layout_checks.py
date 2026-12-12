"""Compile the production sizing/state machine without launching app managers."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
view = (root / "ClangNotch/Views/Notch/ClangNotchContentView.swift").read_text()
# 정책을 다시 구현한 테스트용 코드가 아니라, 실제 프로덕션 enum을 컴파일한다.
mode = view[view.index("enum NotchMode:"):view.index("struct ClangNotchContentView:")]

def block(signature):
    start = view.index("    " + signature)
    end = view.index("\n    }", start) + len("\n    }")
    return view[start:end]

# 실제 뷰, 크기 계산, 타이머는 그대로 두고, 에이전트 상태와 내비게이션은 스텁으로 둔다.
questions = '''
// The 닫기 알약 lives with the other dropdown views; the header only needs its shape here.
struct DismissPill: View {
    @Binding var expanded: Bool
    var scale: CGFloat = 1
    let onCollapse: () -> Void
    let onClear: () -> Void
    var body: some View { EmptyView() }
}
@MainActor final class CodexQuestionLayoutFixture {
    let notchVM: NotchViewModel
    var codexInputRequest: CodexInputRequest?
    var claudeInputRequest: ClaudeInputRequest?
    var showQuestionNotice = false
    var questionExpanded = false
    var questionDismissOpen = false
    var questionStep = 0
    var askingSessionOrigin: (label: SessionLabel, host: String?)? { nil }
    func clearQuestionNotice() {}
    var questionScale: CGFloat { questionExpanded ? 1.4 : 1 }
    var showPermissionNotice = false
    var claudeQuestionAnswer: (([String: Any]) -> Void)? = nil
    var codexQuestionAnswer: (([String: Any]) -> Void)? = nil
    var askingSessionOpenTitle = "Go"
    var askingSessionOpenIcon = "terminal"
    let codexGlowColor = Color.blue
    init(notchVM: NotchViewModel) { self.notchVM = notchVM }
    func goToAskingSession() {}
    // The 다음 단계 드롭다운 has its own view; this fixture checks the plain question.
    func wrapUpDropdown(_ request: ClaudeInputRequest) -> some View { EmptyView() }
    func peekHeight<V: View>(for view: V, width: CGFloat) -> CGFloat { 0 }
    func resetClosedJellyReveal() {}
    // Nothing else holds the dropdown here, so restoring it means closing it.
    func restorePeek() { notchVM.close() }
'''
# 질문 드롭다운이 완료 드롭다운과 공유하는 이동 버튼: 높이 때문에 실제 것을 쓴다.
dropdowns = (root / "ClangNotch/Views/Notch/AgentDropdownViews.swift").read_text()
button_start = dropdowns.index("struct DropdownButton: View {")
questions = dropdowns[button_start:dropdowns.index("\n}\n", button_start) + 3] + "\n" + questions
# 새 디자인(업스트림 1855f27) 뒤 질문의 이동 버튼: 이것도 실제 것을 쓴다.
bar_start = dropdowns.index("struct PeekBarButton: View {")
questions = dropdowns[bar_start:dropdowns.index("\n}\n", bar_start) + 3] + "\n" + questions
# 질문 드롭다운 머리의 세션 이름(업스트림 0d3be00): 실제 것을 쓴다.
for name in ["struct SessionLabel: Equatable {", "struct SessionLabelText: View {"]:
    start = dropdowns.index(name)
    questions = dropdowns[start:dropdowns.index("\n}\n", start) + 3] + "\n" + questions
for signature in ["private var questionNoticeColor:",
                  "private var questionContent:", "private var plainQuestionContent:",
                  "private struct QuestionOptionsView:"]:
    questions += (block(signature).replace("{ goToAskingSession() }", "{ self.goToAskingSession() }")
                  .replace("{ questionStep = $0 }", "{ self.questionStep = $0 }")) + "\n"
if "private var questionHeader:" in view:
    header = block("private var questionHeader:")
    questions += (header.replace("goToAskingSession()", "self.goToAskingSession()")
                  .replace("dismissQuestionNotice()", "self.dismissQuestionNotice()")
                  .replace("clearQuestionNotice()", "self.clearQuestionNotice()")
                  .replace("$questionDismissOpen", ".constant(self.questionDismissOpen)")) + "\n"
for signature in ["private func triggerCodexInputNotice(", "private func triggerClaudeInputNotice(",
                  "private func showInputNotice(",
                  "private func dismissQuestionNotice("]:
    questions += block(signature).replace("private func", "func", 1) + "\n"
questions += "}\n"
questions += '''
@MainActor final class NotchChromeFixture {
    struct State {
        var isLocked = false
        var activePlaceName: String?
        var sessionsNeedingPermission: [Int] = []
        var sessionsAwaitingInput: [Int] = []
        var closedNotchLowBattery: Int?
        var pendingInputRequests: [CodexInputRequest] = []
        var showSourceCodex = true
    }
    let notchVM = NotchViewModel()
    var anyAIActive = false
    var keyboardLockManager = State()
    var tetherMonitor = State()
    var claudeCodeManager = State()
    var codexManager = State()
    var batteryManager = State()
    var settings = State()
    var doneFlash: Int?
    var hasChatQuestions = false
    struct NowPlaying { var isShowing = false }
    var nowPlayingMonitor = NowPlaying()
    var showClosedJellyDismiss = false
    var isHoverGrown = false
    struct Theme { var surface: Color? }
    var theme = Theme()
    // The view model sets these from the screen and the collapse; the fixture sets them itself.
    var isSettlingClosed = false
    var hasPhysicalNotch = true
'''
questions += block("private var baseNotchActive:").replace("private var", "var", 1) + "\n"
questions += block("private var notchActive:").replace("private var", "var", 1) + "\n"
questions += block("private var wingsOut:").replace("private var", "var", 1) + "\n"
questions += (block("private var notchBackground:").replace("private var", "var", 1)
              .replace("notchVM.isSettlingClosed", "isSettlingClosed")
              .replace("notchVM.hasPhysicalNotch", "hasPhysicalNotch")) + "\n}\n"
questions += '''
enum ClosedLowBatteryBadge {
    static let wingIconWidth: CGFloat = 20
    static func width(showsIcon: Bool) -> CGFloat { showsIcon ? 40.5 : 29.5 }
}
enum MediaWaveform {
    struct Style { let width: CGFloat; static let wing = Style(width: 17.8); static let mini = Style(width: 7.4) }
}
struct FixtureSession { let id: String }
@MainActor final class ClosedWingFixture {
    struct Claude {
        var state = ClaudeCodeState()
        var sessionStates: [String: ClaudeCodeState] = [:]
        var pendingInputRequests: [ClaudeInputRequest] = []
        var sessionsNeedingPermission: [Int] = []
        var availableSessions: [FixtureSession] = []
        var hasAnySessionActivity: Bool { state.isActive }
        var hiddenIDs: Set<String> = []
        func isHidden(_ id: String) -> Bool { hiddenIDs.contains(id) }
    }
    struct Codex {
        var state = CodexState()
        var sessionStates: [String: CodexState] = [:]
        var pendingInputRequests: [CodexInputRequest] = []
        var availableSessions: [FixtureSession] = []
        var hasAnySessionActivity: Bool { state.isActive }
    }
    struct Settings {
        var showSourceCodex = true
        var showSourceClaudeCode = true
        var showPermissionIndicator = true
        var nowPlayingMiniWhileWorking = true
        var showClaudeBackgroundShells = true
    }
    struct Tether {
        var activePlaceName: String?
        var connectedLabel = ""
    }
    var claudeCodeManager = Claude()
    var codexManager = Codex()
    var settings = Settings()
    var keyboardLockManager = NotchChromeFixture.State()
    var batteryManager = NotchChromeFixture.State()
    var tetherMonitor = Tether()
    var nowPlayingMonitor = NotchChromeFixture.NowPlaying()
    let notchVM = NotchViewModel()
    var closedDisplayedLabel = ""
    struct DoneFlash { enum Source { case claude, codex }; let id = UUID(); let source: Source }
    var doneFlash: DoneFlash?
    var claudeHasChatQuestion = false
    var codexHasChatQuestion = false
    var claudeHasRealActivity: Bool { claudeCodeManager.state.isActive }
    var codexHasRealActivity: Bool { settings.showSourceCodex && codexManager.state.isActive }
    func extractCodexModelName(_ value: String) -> String? { nil }
    func extractModelName(_ value: String) -> String? { nil }
    func layout() -> (leftVisible: Bool, claudeOnRight: Bool, leftWidth: CGFloat, rightWidth: CGFloat, batteryWings: Bool) {
'''
# 뷰가 가진 것과 같은 날개 캡.
questions = questions.replace("    func layout() -> (leftVisible", "".join(
    line.replace("private static", "static") + "\n" for line in view.splitlines()
    if "static let wingLabelCap" in line or "static let wingDetailCap" in line) + "    func layout() -> (leftVisible", 1)
# 헤더가 보는 세션: 다음 프롬프트 전까지 숨겨진 것을 뺀, 뷰가 가진 것과 같은 목록.
questions = questions.replace("    var codexHasRealActivity", block("private var visibleClaudeStates:") + "\n    var codexHasRealActivity", 1)
# 뷰 렌더링 없이, 닫힌 헤더가 상태를 모아 `ClosedWingPlan`에 넘기는 부분을 정확히 그대로 실행한다.
questions += block("private var closedHeader:").split("{", 1)[1].split("        if !plan.hasAnyContent {")[0]
questions += '''
        return (plan.hasLeftWing, plan.showsSimultaneousClaudeWing, plan.leftWingWidth, plan.baseRightWingWidth, plan.showsBatteryWings)
    }
'''
questions += block("private var closedWingMetrics:") + "\n}\n"
# 드롭다운의 이동 버튼: 지금 보이는 질문을 한 세션을 찾는 실제 코드, 목적지 제목·아이콘은 스텁.
questions += '''
@MainActor final class AskingSessionFixture {
    struct DoneFlash { enum Source { case claude, codex } }
    struct Codex {
        var availableSessions: [FixtureSession] = []
        var sessionStates: [String: CodexState] = [:]
    }
    struct Claude {
        var sessionsAwaitingInput: [FixtureSession] = []
        var sessionStates: [String: ClaudeCodeState] = [:]
    }
    var codexManager = Codex()
    var claudeCodeManager = Claude()
    var codexInputRequest: CodexInputRequest?
    var claudeInputRequest: ClaudeInputRequest?
    func openTitle(_ source: DoneFlash.Source, _ id: String) -> String { "\\(source) \\(id)" }
    func openIcon(_ source: DoneFlash.Source, _ id: String) -> String { source == .codex ? "macwindow" : "terminal-\\(id)" }
'''
for signature in ["private var askingSessionOpenTitle:", "private var askingSessionOpenIcon:", "private var askingSession:"]:
    questions += block(signature).replace("private var", "var", 1) + "\n"
questions += "}\n"
with tempfile.TemporaryDirectory(prefix="clangnotch-layout-checks-") as folder:
    temp = Path(folder)
    enum_file = temp / "NotchMode.swift"
    # NotchMotion은 NotchPalette.ink를 쓴다: 그 뷰 파일의 나머지가 아니라 enum만 가져온다.
    components = (root / "ClangNotch/Views/Notch/NotchDashboardComponents.swift").read_text()
    start = components.index("enum NotchPalette {")
    palette = components[start:components.index("\n}\n", start) + 3]
    enum_file.write_text("import SwiftUI\nimport AppKit\nfunc L(_ korean: String, _ english: String) -> String { korean }\n" + palette + mode + questions)
    binary = temp / "checks"
    subprocess.run([
        "xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
        str(root / "ClangNotch/Models/NotchSizing.swift"),
        str(root / "ClangNotch/Models/NotchViewModel.swift"),
        str(root / "ClangNotch/Models/CodexModels.swift"),
        str(root / "ClangNotch/Models/AgentInputModels.swift"),
        str(root / "ClangNotch/Models/ClaudeCodeModels.swift"),
        str(root / "ClangNotch/Views/Notch/NotchShape.swift"),
        str(root / "ClangNotch/Views/Notch/NotchGlass.swift"),
        str(root / "ClangNotch/Views/Notch/DoneCheckmarkView.swift"),
        str(root / "ClangNotch/Views/Notch/NotchMotion.swift"),
        str(root / "ClangNotch/Views/Notch/ThinScrollers.swift"),
        str(root / "ClangNotch/Views/Notch/ClosedAgentIconStack.swift"),
        str(root / "ClangNotch/Views/Notch/ClosedWingPlan.swift"),
        str(root / "ClangNotch/Views/Notch/ClaudeIconHat.swift"),
        str(root / "ClangNotch/Window/NotchDetector.swift"),
        str(enum_file), str(root / "tests/NotchLayoutChecks.swift"),
        "-o", str(binary),
    ], check=True)
    subprocess.run([str(binary)], check=True)
