import AppKit

/// `open ClangNotch.app --args --demo [--demo-scene claude|codex|both|ssh|tools|many|airpods|airpodslid|airpodslow|media|osd|lowbattery|tether|macbattery]`:
/// 노치가 가상의 Claude Code·Codex 세션(`tools`는 가상의 볼륨·배터리 데이터)으로
/// 화면 녹화용 동작을 한다. 실제 데이터는 읽지 않으므로 이 Mac의
/// 프로젝트 이름, 경로, 기기, 복사한 텍스트, 계정 잔액이 영상에 들어갈 수 없다.
enum DemoMode {
    static let isActive = CommandLine.arguments.contains("--demo")

    enum Scene: String { case claude, codex, both, ssh, tools, many, airpods, airpodslid, airpodslow, media, osd, lowbattery, tether, macbattery }

    /// 모든 장면의 시계는 시작 시 효과(3초 글로우와 0.3초 페이드)가 사라진 뒤,
    /// 실행으로부터 이만큼 지나서 시작한다: 실행 시점에 시작하면 첫 드롭다운이 글로우 안에서
    /// 내려와 둘이 하나의 효과처럼 보였다(2026-11-11). 녹화도 여기서부터 시작한다.
    static let startDelay: TimeInterval = 4

    static var scene: Scene {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--demo-scene"), index + 1 < args.count else { return .both }
        return Scene(rawValue: args[index + 1]) ?? .both
    }
}

/// 고정된 56초 스크립트 하나를 반복 재생하므로, 녹화를 그에 맞춰 시간을 잡을 수 있다.
/// claude / codex: 첫 세션은 2초에 시작하고, 두 번째가 9초에 합류해 17초부터 25초까지 질문한다
/// (질문 드롭다운, NEEDS YOU). 둘은 30초와 40초에 끝난다(완료 드롭다운).
/// both: Claude 세션 하나는 2초부터, Codex 세션 하나는 9초부터. Claude의 질문은 17초부터,
/// Codex의 질문은 24초부터 떠 있고, 31초와 36초에 끝난다. Claude 질문은
/// 노치에서 옵션을 골라 답할 수 있다. 마지막 몇 초는 마지막으로 훑어볼 수 있게 조용하다.
/// many: Claude 세션이 2초부터 3초마다 하나씩 합류하고(최대 5개), 17초부터는 Codex 세션이
/// (최대 3개) 합류해 윙의 아이콘 지그재그가 커진다. 모두 40–45초쯤 끝난다.
@MainActor
final class DemoDriver {
    static let shared = DemoDriver()

    static let loopLength: TimeInterval = 56

    private var task: Task<Void, Never>?
    /// 이번 반복에서 질문 드롭다운으로 답한 질문.
    private var answered: Set<String> = []
    /// 이번 반복에서 다음 단계 드롭다운으로 답한 다음 단계 상자.
    private var answeredNextSteps: Set<String> = []
    private init() {}

    /// 질문 드롭다운에서 고르면(`PermissionRequestCenter.answerQuestion`) 질문이 끝난다.
    func answer(sessionId: String) {
        answered.insert(sessionId)
    }

    /// 다음 단계 드롭다운의 버튼을 누르면(`PermissionRequestCenter.answerNextStep`) 상자가 끝난다.
    func answerNextStep(sessionId: String) {
        answeredNextSteps.insert(sessionId)
    }

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(DemoMode.startDelay))
            guard !Task.isCancelled else { return }
            await self?.play()
        }
    }

    private func play() async {
        if DemoMode.scene == .tools {
            applyTools()
            return
        }
        // lowbattery: 유휴 상태의 노치. 닫힌 노치 기준으로 순위가 매겨진 iPhone이 12%로 떨어져
        // 그 배터리가 윙에 표시된다(배터리 부족 날개).
        if DemoMode.scene == .lowbattery {
            applyTools(iPhonePercent: 12)
            BatteryManager.shared.demoPriorityIDs = ["demo-iphone"]
            return
        }
        // tether: 저장된 장소에서 iPhone에 테더링: 붉은 글로우, 윙의 장소와
        // 시간, 테더링 드롭다운, 그리고 Speed 탭의 SKT 공유 데이터 잔액.
        if DemoMode.scene == .tether {
            applyTools()
            let now = Date()
            TWorldSession.shared.demoApply(TWorldBalance(totalKB: 40 * 1_048_576,
                                                         usedKB: 13.62 * 1_048_576, remainingKB: 26.38 * 1_048_576,
                                                         fetchedAt: now.addingTimeInterval(-4 * 60)))
            TetherPlaceMonitor.shared.demoTether(place: L("집", "Home"))
            return
        }
        // macbattery: 유휴 상태의 노치. 이 Mac의 카드가 12초마다 내려오며 20%, 그다음 10%.
        if DemoMode.scene == .macbattery {
            var level = 20
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                AirPodsDropdown.shared.demoShowMacLow(level: level)
                level = level == 20 ? 10 : 20
                try? await Task.sleep(for: .seconds(10))
            }
            return
        }
        // airpodslow: 유휴 상태의 노치. 12초마다 배터리 부족 카드: 왼쪽 버드가
        // 부족한 AirPods Pro(분리), 그다음 18%의 AirPods Max.
        if DemoMode.scene == .airpodslow {
            var max = false
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                AirPodsDropdown.shared.demoShowLow(max: max)
                max.toggle()
                try? await Task.sleep(for: .seconds(10))
            }
            return
        }
        // airpods: 유휴 상태의 노치. 에어팟 드롭다운이 12초마다 내려온다. AirPods Pro, 그다음 Max.
        if DemoMode.scene == .airpods {
            var max = false
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                AirPodsDropdown.shared.demoShow(max: max)
                max.toggle()
                try? await Task.sleep(for: .seconds(10))
            }
            return
        }
        // airpodslid: 유휴 상태의 노치, 한 번에 26초. 케이스가 열리고 AirPods Pro가 내려온다(2초),
        // 왼쪽 버드가 나오며 카드가 나뉘고(5초), 그 위로 뚜껑이 닫히며 카드가
        // 접힌다(8.5초). AirPods Max는 12초에 내려와 17초에 접힌다. 모든 접기는 여기서 스크립트로
        // 정해 두므로 이 Mac의 접기 시간 설정이 녹화를 바꾸지 않는다.
        if DemoMode.scene == .airpodslid {
            let card = AirPodsDropdown.shared
            card.demoKeeps = true
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                card.demoShow(max: false)
                try? await Task.sleep(for: .seconds(3))
                card.demoTakeBudOut()
                try? await Task.sleep(for: .milliseconds(3500))
                card.demoFold()
                try? await Task.sleep(for: .milliseconds(3500))
                card.demoShow(max: true)
                try? await Task.sleep(for: .seconds(5))
                card.demoFold()
                try? await Task.sleep(for: .seconds(9))
            }
            return
        }
        // media: 유휴 상태의 노치, 한 번에 36초. 트랙이 시작되면(2초) 미디어 드롭다운이 내려와
        // 7초에 접히고, 윙에는 앨범 그림과 음파 막대가 남는다. 다음 트랙은
        // 13초에 시작하고 그 카드는 26초까지 내려와 있어서, 핀으로 고정해 끌고 다닐 수 있을 만큼 길다
        // (녹화의 커서가 그렇게 한다). 그다음에는 한 회가 끝날 때까지 다시 윙만 보인다.
        if DemoMode.scene == .media {
            let card = AirPodsDropdown.media, monitor = NowPlayingMonitor.shared
            card.demoKeeps = true
            func track(_ title: String, _ artist: String, hue: CGFloat, length: TimeInterval, at elapsed: TimeInterval) -> NowPlaying {
                let art = Self.demoArtwork(hue: hue)
                var playing = NowPlaying(title: title, artist: artist, bundleID: "com.apple.Music", appName: "Music",
                                         isPlaying: true, artwork: art)
                playing.accent = NowPlaying.accent(of: art)
                playing.duration = length
                playing.elapsed = elapsed
                playing.elapsedAt = Date()
                playing.rate = 1
                return playing
            }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                let first = track("Low Tide", "Marlow Keys", hue: 0.57, length: 214, at: 41)
                monitor.demoApply(first)
                card.demoShowMedia(first)
                try? await Task.sleep(for: .seconds(5))
                card.demoFold()
                try? await Task.sleep(for: .seconds(6))
                let second = track("Paper Lanterns", "June Okada", hue: 0.07, length: 187, at: 0)
                monitor.demoApply(second)
                card.demoShowMedia(second)
                try? await Task.sleep(for: .seconds(13))
                card.demoFold()
                try? await Task.sleep(for: .seconds(8))
                monitor.demoApply(nil)
                try? await Task.sleep(for: .seconds(2))
            }
            return
        }
        // osd: 유휴 상태의 노치. 15초마다 조절창이 볼륨을 끝까지 올렸다가 다시 내리고,
        // 이어서 밝기를 줄였다가 되돌린다.
        if DemoMode.scene == .osd {
            // (볼륨 또는 밝기, 16분의 몇 단계인지, 다음까지의 ms)
            let up = (8...16).map { (true, $0, 160) }, down = (6...15).reversed().map { (true, $0, 140) }
            let dim = (4...12).reversed().map { (false, $0, 160) }, brighten = (5...12).map { (false, $0, 160) }
            var plan = up + [(true, 16, 920)] + down  // 16이 두 번: 아이콘이 꼭대기에서 튄다
            plan[plan.count - 1].2 = 2200
            plan += dim
            plan[plan.count - 1].2 = 500
            plan += brighten
            plan[plan.count - 1].2 = 3500
            let osd = SystemControlOSD.shared
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                for (volume, level, pause) in plan {
                    if volume { osd.demoVolume(Double(level) / 16) } else { osd.demoBrightness(Double(level) / 16) }
                    try? await Task.sleep(for: .milliseconds(pause))
                }
            }
            return
        }
        let scripts = Self.scripts(for: DemoMode.scene)
        var loop = 0
        while !Task.isCancelled {
            let began = Date()
            var completed: Set<String> = []
            answered = []
            answeredNextSteps = []
            while Date().timeIntervalSince(began) < Self.loopLength, !Task.isCancelled {
                render(scripts, at: Date().timeIntervalSince(began), loop: loop, began: began, completed: &completed)
                try? await Task.sleep(for: .milliseconds(250))
            }
            loop += 1
        }
    }

    // MARK: - 스크립트

    private enum Agent {
        case claude(ClaudeEntrypoint)
        case codex
    }

    private struct Step {
        /// 세션 시작 후 경과 초.
        let after: TimeInterval
        let tool: String
        let argument: String
        var change: ToolChange? = nil
    }

    private struct Question {
        let header: String
        let text: String
        let options: [(String, String)]
    }

    private struct NextStep {
        let recap: String
        let ask: String
        /// (버튼, 그 버튼이 보내는 메시지)
        let actions: [(String, String)]
    }

    private struct Script {
        let name: String
        var agent: Agent
        let prompt: String
        let answer: String
        var start: TimeInterval
        var end: TimeInterval
        var steps: [Step]
        var question: Question? = nil
        /// 질문이 떠 있는 시점. 그 전에 노치에서 옵션을 고르면 거기서 끝난다.
        var asks: ClosedRange<TimeInterval> = 17...25
        /// 세션이 실행되는 SSH 호스트(SSH 원격 세션). 이 Mac의 세션이면 nil.
        var host: String? = nil
        /// Claude 전용: 턴을 시작할 때의 캐시된 컨텍스트로, 세션이 자동 압축
        /// ("곧 압축될 수 있음")에 가깝게 앉아 있을 수 있게 한다. 이후 천천히 늘어나며,
        /// 안내가 보이고 막대가 아직 주황색인 1M 윈도우의 87–89%에 머문다.
        var nearCompaction = false
        /// 턴 이후의 Claude 앱 다음 단계 상자로, 노치에서 답할 수 있다(실험 기능).
        var nextStep: NextStep? = nil
        /// 상자가 떠 있는 시점. 그 전에 노치에서 버튼을 고르면 거기서 끝난다.
        var offers: ClosedRange<TimeInterval> = 30.5...46
        var id: String {
            if case .codex = agent { return "demo-\(name)" }
            return "Claude:/Users/demo/Projects/\(name)"
        }
        var path: String { "/Users/demo/Projects/\(name)" }
    }

    private static func scripts(for scene: DemoMode.Scene) -> [Script] {
        let orbit = Script(
            name: "orbit-api", agent: .claude(.desktop),
            prompt: "Add regional tax to invoice totals",
            answer: "Invoice totals now include regional tax. All 48 billing tests pass.",
            start: 2, end: 30, steps: [
                Step(after: 1.5, tool: "Read", argument: "src/billing/invoice.ts"),
                Step(after: 3, tool: "Grep", argument: "applyTax"),
                Step(after: 4.5, tool: "Edit", argument: "src/billing/invoice.ts", change: ToolChange(file: "src/billing/invoice.ts", lines: [
                    .init(kind: .removed, text: "  return subtotal"),
                    .init(kind: .added, text: "  return subtotal + applyTax(subtotal, region)"),
                ])),
                Step(after: 8, tool: "Bash", argument: "pnpm test billing"),
                Step(after: 14, tool: "Edit", argument: "src/billing/tax.ts", change: ToolChange(file: "src/billing/tax.ts", lines: [
                    .init(kind: .added, text: "export const applyTax = (amount: number, region: Region) =>"),
                    .init(kind: .added, text: "  Math.round(amount * rates[region] * 100) / 100"),
                ])),
                Step(after: 20, tool: "Bash", argument: "pnpm test"),
            ])
        let lumen = Script(
            name: "lumen-web", agent: .claude(.terminal),
            prompt: "Add a dark mode toggle to settings",
            answer: "Dark mode toggle added to the settings page, next to the language picker.",
            start: 9, end: 40, steps: [
                Step(after: 1.5, tool: "Glob", argument: "app/**/page.tsx"),
                Step(after: 4, tool: "Read", argument: "app/settings/page.tsx"),
                Step(after: 17, tool: "Write", argument: "app/settings/theme.tsx"),
                Step(after: 23, tool: "Bash", argument: "pnpm lint"),
            ], question: Question(header: "Theme", text: "Where should the dark mode toggle go?", options: [
                ("Settings page", "Next to the language picker"),
                ("Header", "One click from every page"),
            ]))
        let atlas = Script(
            name: "atlas-cli", agent: .codex,
            prompt: "Retry failed uploads with backoff",
            answer: "Uploads now retry with exponential backoff, capped at 5 attempts.",
            start: 2, end: 35, steps: [
                Step(after: 2, tool: "exec", argument: "rg -n \"upload\" src"),
                Step(after: 6, tool: "apply_patch", argument: "src/retry.rs"),
                Step(after: 12, tool: "exec", argument: "cargo test retry"),
                Step(after: 20, tool: "exec", argument: "cargo test"),
            ])
        let prism = Script(
            name: "prism-app", agent: .codex,
            prompt: "Build the onboarding screens",
            answer: "Three onboarding screens added, with skip and progress dots.",
            start: 9, end: 40, steps: [
                Step(after: 2, tool: "exec", argument: "ls src/screens"),
                Step(after: 17, tool: "apply_patch", argument: "src/screens/Onboarding.tsx"),
                Step(after: 24, tool: "exec", argument: "npm test"),
            ], question: Question(header: "Onboarding", text: "How many intro screens should it have?", options: [
                ("Three", "Welcome, permissions, done"),
                ("One", "A single welcome screen"),
            ]))

        switch scene {
        case .claude:
            // 데스크톱 세션은 앱의 다음 단계 상자로 끝나며, 노치에서 고른다.
            var desktop = orbit
            desktop.nearCompaction = true
            desktop.nextStep = NextStep(
                recap: "Invoice totals now include regional tax. All 48 billing tests pass.",
                ask: "Open a pull request for the tax change?",
                actions: [("Open PR", "Open a pull request for the regional tax change"),
                          ("Not yet", "Leave it on the branch for now")])
            return [desktop, lumen]
        case .codex: return [atlas, prism]
        case .tools, .airpods, .airpodslid, .airpodslow, .media, .osd, .lowbattery, .tether, .macbattery: return []

        case .ssh:
            // 이 Mac의 세션 하나와 SSH 호스트의 세션 하나: 원격 세션은 행에 "SSH · host"를 표시하고,
            // 17초부터 질문하며(노치에서 답할 수 있다), 둘 다 Done 카드로 끝난다
            // (원격 세션의 버튼은 확인).
            var local = orbit
            local.end = 37
            var remote = lumen
            remote.agent = .claude(.ssh)
            remote.host = "build-box"
            remote.start = 6
            remote.end = 30
            return [local, remote]
        case .many:
            let claudeNames = ["orbit-api", "lumen-web", "nova-docs", "pulse-ios", "relay-bot"]
            let codexNames = ["atlas-cli", "prism-app", "quill-sdk"]
            let claude = claudeNames.enumerated().map { index, name in
                var script = index.isMultiple(of: 2) ? orbit : lumen
                script = Script(name: name, agent: script.agent, prompt: script.prompt,
                                answer: script.answer, start: 2 + Double(index) * 3, end: 40 + Double(index),
                                steps: script.steps)
                return script
            }
            let codex = codexNames.enumerated().map { index, name in
                let base = index.isMultiple(of: 2) ? atlas : prism
                return Script(name: name, agent: .codex, prompt: base.prompt,
                              answer: base.answer, start: 17 + Double(index) * 3, end: 42 + Double(index),
                              steps: base.steps)
            }
            return claude + codex
        case .both:
            var claude = orbit
            claude.nearCompaction = true
            claude.end = 31
            claude.question = lumen.question
            claude.asks = 17...23
            var codex = atlas
            codex.start = 9
            codex.end = 36
            codex.question = Question(header: "Retries", text: "Retry uploads on 4xx errors too?", options: [
                ("No", "Only network errors and 5xx"),
                ("Yes", "Every failed upload"),
            ])
            codex.asks = 24...30
            return [claude, codex]
        }
    }

    // MARK: - 렌더링

    private func render(_ scripts: [Script], at t: TimeInterval, loop: Int, began: Date, completed: inout Set<String>) {
        let now = Date()
        func time(_ offset: TimeInterval) -> Date { began.addingTimeInterval(offset) }

        var claudeSessions: [ClaudeSession] = []
        var claudeStates: [String: ClaudeCodeState] = [:]
        var codexSessions: [CodexSession] = []
        var codexStates: [String: CodexState] = [:]
        var codexProgress: TimeInterval = 0

        for script in scripts {
            let progress = max(0, min(t, script.end) - script.start)
            let working = t >= script.start && t < script.end
            let asking = script.question != nil && script.asks.contains(t) && !answered.contains(script.id)
            // 단계, 절대 시각: 각 단계는 다음 단계가 시작될 때까지 이어지며 최대 2.5초.
            var active: (Int, Step, TimeInterval)?
            var finished: [(Int, Step, TimeInterval, TimeInterval)] = []
            for (index, step) in script.steps.enumerated() {
                let begin = script.start + step.after
                guard t >= begin else { continue }
                let next = index + 1 < script.steps.count ? script.start + script.steps[index + 1].after : script.end
                let stop = min(next, begin + 2.5)
                if t >= stop { finished.insert((index, step, begin, stop), at: 0) } else { active = (index, step, begin) }
            }

            switch script.agent {
            case .claude(let entrypoint):
                let session = ClaudeSession(pid: 0, workspaceFolders: [script.path], ideName: "Claude",
                                            cwd: script.path, remoteHost: script.host)
                var state = ClaudeCodeState()
                state.model = "claude-opus-5-5"
                state.cwd = script.path
                state.entrypoint = entrypoint
                state.lastUpdateTime = now
                state.tokenUsage = ClaudeTokenUsage(inputTokens: 2_400 + Int(progress * 180),
                                                    cacheReadInputTokens: script.nearCompaction
                                                        ? 338_000 + Int(progress * 150) : 30_000 + Int(progress * 2_600),
                                                    cacheCreationInputTokens: 3_100 + Int(progress * 420))
                state.recentMessages = [ClaudeMessage(role: .user, text: script.prompt)]
                state.lastUserPrompt = script.prompt
                func tool(_ index: Int, _ step: Step, _ begin: TimeInterval) -> ClaudeToolExecution {
                    var tool = ClaudeToolExecution(id: "demo-\(loop)-\(script.name)-\(index)", toolName: step.tool,
                                                   argument: step.argument, startTime: time(begin))
                    tool.change = step.change
                    return tool
                }
                state.recentTools = finished.map { var done = tool($0.0, $0.1, $0.2); done.endTime = time($0.3); return done }
                if let (index, step, begin) = active { state.activeTools = [tool(index, step, begin)] }
                if working {
                    state.turnStartTime = time(script.start)
                    state.isThinking = state.activeTools.isEmpty && !asking
                }
                if asking, let question = script.question {
                    state.pendingInputRequests = [ClaudeInputRequest(id: "demo-\(loop)-\(script.name)-question", input: [
                        "questions": [[
                            "header": question.header,
                            "question": question.text,
                            "options": question.options.map { ["label": $0.0, "description": $0.1] },
                        ]],
                    ])]
                }
                if let next = script.nextStep, script.offers.contains(t), !answeredNextSteps.contains(script.id),
                   let box = ClaudeInputRequest.wrapUp(id: "demo-\(loop)-\(script.name)-next", input: [
                       "recap": next.recap, "ask": next.ask,
                       "actions": next.actions.map { ["label": $0.0, "message": $0.1] },
                   ]) {
                    state.pendingInputRequests.append(box)
                }
                claudeSessions.append(session)
                claudeStates[session.id] = state
                if t >= script.end, completed.insert(script.id).inserted {
                    ClaudeCodeManager.shared.demoComplete(CompletedTurn(sessionId: session.id, answer: script.answer,
                                                                        elapsed: script.end - script.start))
                }

            case .codex:
                let session = CodexSession(id: script.id, cwd: script.path,
                                           timestamp: time(0),
                                           jsonlFile: URL(fileURLWithPath: "/dev/null"))
                var state = CodexState()
                state.model = "gpt-6"
                state.lastUpdateTime = now
                state.lastUserPrompt = script.prompt
                let tokens = 24_000 + Int(progress * 1_760)
                state.tokenUsage = CodexTokenUsage(contextTokens: tokens, modelContextWindow: 272_000)
                func tool(_ index: Int, _ step: Step, _ begin: TimeInterval) -> CodexToolExecution {
                    CodexToolExecution(id: "demo-\(loop)-\(script.name)-\(index)", toolName: step.tool,
                                       argument: step.argument, startTime: time(begin))
                }
                state.recentTools = finished.map {
                    var done = tool($0.0, $0.1, $0.2)
                    done.endTime = time($0.3)
                    done.exitCode = 0
                    return done
                }
                if let (index, step, begin) = active { state.activeTools = [tool(index, step, begin)] }
                if working {
                    state.isTurnInProgress = true
                    state.turnStartTime = time(script.start)
                    state.isThinking = state.activeTools.isEmpty && !asking
                }
                if asking, let question = script.question {
                    // 앱 질문(비동기), 실험 기능을 켰을 때 노치에서 답할 수 있는 종류.
                    state.pendingInputRequest = CodexInputRequest(id: "demo-\(loop)-\(script.name)-question", questions: [
                        AgentInputQuestion(header: question.header, question: question.text,
                                           options: question.options.map { AgentInputOption(label: $0.0, description: $0.1) }),
                    ], isAsync: true)
                }
                codexSessions.append(session)
                codexStates[session.id] = state
                codexProgress = max(codexProgress, progress)
                if t >= script.end, completed.insert(script.id).inserted {
                    CodexManager.shared.demoComplete(CompletedTurn(sessionId: session.id, answer: script.answer,
                                                                   elapsed: script.end - script.start))
                }
            }
        }

        ClaudeCodeManager.shared.demoApply(sessions: claudeSessions, states: claudeStates)
        // 질문과 다음 단계 상자는 모두 실험 기능을 켰을 때처럼 노치에서 답할 수 있다.
        PermissionRequestCenter.shared.demoSetAnswerable(
            Set(claudeStates.filter { $0.value.pendingInputRequests.contains { !$0.isWrapUp } }.keys),
            nextSteps: Set(claudeStates.filter { $0.value.pendingInputRequests.contains { $0.isWrapUp } }.keys))
        // 에이전트 하나가 없는 장면은 그 사용량 카드도 표시하지 않는다.
        let codexLimits = codexSessions.isEmpty ? CodexRateLimits() : CodexRateLimits(
            primary: CodexRateLimitWindow(usedPercent: 34 + codexProgress * 0.3, windowMinutes: 300,
                                          resetsAt: now.addingTimeInterval(3 * 3600 + 20 * 60)),
            secondary: CodexRateLimitWindow(usedPercent: 21, windowMinutes: 7 * 24 * 60,
                                            resetsAt: now.addingTimeInterval(4 * 86_400 + 6 * 3600)),
            planType: "pro")
        CodexManager.shared.demoApply(sessions: codexSessions, states: codexStates, rateLimits: codexLimits)
        ClaudeUsageManager.shared.demoApply(claudeSessions.isEmpty ? .empty : ClaudeUsageData(
            fiveHour: .init(percentage: 46 + max(0, min(t, 40) - 2) * 0.25, resetsAt: now.addingTimeInterval(2 * 3600 + 10 * 60)),
            sevenDay: .init(percentage: 31, resetsAt: now.addingTimeInterval(3 * 86_400 + 9 * 3600)),
            opus: nil, sonnet: nil, fable: nil))
    }

    // MARK: - 아트워크

    /// 가상의 앨범 커버(해와 수평선이 있는 부드러운 투톤 정사각형)로, 녹화에
    /// 실제 아트워크가 들어가지 않게 한다. `hue` 0…1이 색을 정한다.
    static func demoArtwork(hue: CGFloat) -> NSImage {
        let side: CGFloat = 240
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            let top = NSColor(hue: hue, saturation: 0.75, brightness: 0.95, alpha: 1)
            let bottom = NSColor(hue: (hue + 0.08).truncatingRemainder(dividingBy: 1), saturation: 0.85, brightness: 0.45, alpha: 1)
            NSGradient(starting: bottom, ending: top)?.draw(in: rect, angle: 90)
            NSColor(hue: (hue + 0.52).truncatingRemainder(dividingBy: 1), saturation: 0.35, brightness: 1, alpha: 0.9).setFill()
            NSBezierPath(ovalIn: NSRect(x: side * 0.3, y: side * 0.36, width: side * 0.4, height: side * 0.4)).fill()
            NSColor(hue: hue, saturation: 0.9, brightness: 0.3, alpha: 0.85).setFill()
            NSBezierPath(rect: NSRect(x: 0, y: 0, width: side, height: side * 0.42)).fill()
            return true
        }
    }

    // MARK: - 도구

    private func applyTools(iPhonePercent: Int = 64) {
        let now = Date()
        // 노치가 에이전트 탭으로 먼저 열릴 수 있다: 그 사용량 카드가 "sign in"으로 읽히면 안 된다.
        CodexManager.shared.demoApply(sessions: [], states: [:], rateLimits: CodexRateLimits(
            primary: CodexRateLimitWindow(usedPercent: 34, windowMinutes: 300, resetsAt: now.addingTimeInterval(3 * 3600 + 20 * 60)),
            secondary: CodexRateLimitWindow(usedPercent: 21, windowMinutes: 7 * 24 * 60, resetsAt: now.addingTimeInterval(4 * 86_400)),
            planType: "pro"))
        ClaudeUsageManager.shared.demoApply(ClaudeUsageData(
            fiveHour: .init(percentage: 46, resetsAt: now.addingTimeInterval(2 * 3600 + 10 * 60)),
            sevenDay: .init(percentage: 31, resetsAt: now.addingTimeInterval(3 * 86_400 + 9 * 3600)),
            opus: nil, sonnet: nil, fable: nil))

        func app(_ pid: pid_t, _ bundleID: String, _ name: String, _ path: String, _ gain: Float) -> AudioApp {
            AudioApp(pid: pid, processObjectID: 0, bundleID: bundleID, name: name,
                     icon: NSWorkspace.shared.icon(forFile: path), gain: gain)
        }
        AudioMixerManager.shared.demoApply([
            app(90_001, "com.apple.Music", "Music", "/System/Applications/Music.app", 0.8),
            app(90_002, "com.apple.Safari", "Safari", "/Applications/Safari.app", 1.0),
            app(90_003, "com.apple.podcasts", "Podcasts", "/System/Applications/Podcasts.app", 0.45),
            app(90_004, "com.apple.FaceTime", "FaceTime", "/System/Applications/FaceTime.app", 1.0),
        ])

        func device(_ id: String, _ name: String, _ symbol: String, _ percent: Int, charging: Bool = false,
                    parts: [BatteryPart] = [], minutesLeft: Int? = nil) -> BatteryDevice {
            BatteryDevice(id: id, name: name, symbol: symbol, percent: percent, charging: charging, live: true,
                          seenAt: now, parts: parts, minutesLeft: minutesLeft)
        }
        BatteryManager.shared.demoApply([
            device("mac", "MacBook Pro", "macbook", 82, minutesLeft: 344),
            device("demo-iphone", "iPhone", "iphone", iPhonePercent),
            device("demo-ipad", "iPad Pro", "ipad", 91, charging: true),
            device("demo-airpodspro", "AirPods Pro", "airpodspro", 74,
                   parts: [BatteryPart(label: "L", percent: 78), BatteryPart(label: "R", percent: 74),
                           BatteryPart(label: "케이스", percent: 55)]),
            device("demo-airpodsmax", "AirPods Max", "airpodsmax", 46),
        ])
    }
}
