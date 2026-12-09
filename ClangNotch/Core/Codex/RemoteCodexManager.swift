//
//  RemoteCodexManager.swift
//  ClangNotch
//
//  SSH 호스트에서 실행 중인 Codex 세션을 노치에 미러링한다.
//

import Foundation

/// `AppSettings.remoteCodexHosts`의 각 호스트마다(`remoteCodexEnabled`가 켜져 있는 동안)
/// `RemoteSessionFollower`가 호스트의 Codex가 세션 파일에 덧붙이는 내용을 받아
/// (`~/.codex/sessions/**/rollout-*.jsonl`) `CodexSession.remoteMirrorRoot/<host>/` 아래의
/// 같은 이름 파일에 쓴다. `CodexManager`는 이 Mac의 자체 세션 옆에서 그 폴더를 스캔하므로,
/// 원격 세션도 로컬 세션처럼 동작한다: 윙, 질문, Done, 세션 화면.
///
/// 호스트에는 아무것도 설치하거나 바꾸지 않는다. 노치가 보여 주는 모든 내용은 Codex가 세션 파일에
/// 이미 쓰고, 훅은 그것을 되풀이할 뿐이며, Codex 훅은 호스트마다 신뢰 설정이 필요하기 때문이다.
/// 파일에 담기지 않는 것은 로컬 전용으로 남는다: 승인 요청(훅)과 노치에서 질문에 답하기
/// (Codex 자체 소켓).
@MainActor
final class RemoteCodexManager: ObservableObject {
    static let shared = RemoteCodexManager()

    /// 호스트별로 사람이 읽을 수 있는 연결 상태. 설정 화면용.
    @Published private(set) var statuses: [String: String] = [:]

    private var hosts: [String] = []
    private var followers: [String: RemoteSessionFollower] = [:]
    private var hostsWithCodex: Set<String> = []

    private init() {}

    /// 호스트에서 Codex 프로세스가 실행 중인지 여부. follower가 마지막으로 보고한 값 기준이다. 이미 없어진
    /// Codex가 working 상태로 남긴 세션은 이 값으로 정리된다 (`CodexManager.clearEndedSessions`).
    func codexRunning(on host: String) -> Bool { hostsWithCodex.contains(host) }

    /// 실행 시, 또는 에이전트를 켜거나 껐을 때: 아무것도 묻지 않고 모든 호스트를 처음부터 다시 시작한다.
    func apply() {
        stopAll()
        try? FileManager.default.removeItem(at: CodexSession.remoteMirrorRoot)
        sync()
    }

    /// 설정의 스위치와 호스트 목록을 따른다: 빠진 호스트는 제거하고 새 호스트는
    /// 연결한다. `asking`은 사용자가 방금 추가한 호스트로, 그 호스트의 질문(신뢰할까요? 비밀번호?)은
    /// 창을 열 수 있다.
    func sync(asking: String? = nil) {
        let settings = AppSettings.shared
        let wanted = settings.showSourceCodex && settings.remoteCodexEnabled && !DemoMode.isActive
            ? SSHHost.list(settings.remoteCodexHosts) : []
        for host in hosts where !wanted.contains(host) { stop(host) }
        for host in wanted where !hosts.contains(host) {
            guard SSHHost.isValid(host) else {
                statuses[host] = L("잘못된 주소", "Invalid address")
                continue
            }
            connect(host, interactive: host == asking)
        }
        hosts = wanted
        statuses = statuses.filter { wanted.contains($0.key) }
    }

    /// 다시 연결: 이 호스트를 다시 연결하며, 이번에는 질문할 수 있다.
    func reconnect(_ host: String) {
        guard hosts.contains(host), SSHHost.isValid(host) else { return }
        stop(host)
        connect(host, interactive: true)
    }

    func stopAll() {
        hosts.forEach(stop)
        hosts = []
    }

    private func stop(_ host: String) {
        followers.removeValue(forKey: host)?.stop()
        emptyMirror(host, keepFolder: false)
    }

    private func connect(_ host: String, interactive: Bool) {
        let directory = CodexSession.remoteMirrorRoot.appendingPathComponent(host, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let follower = RemoteSessionFollower(host: host, source: .codex, sink: .files(directory)) { [weak self] event in
            self?.handle(event, host: host)
        }
        followers[host] = follower
        follower.start(interactive: interactive)
    }

    private func handle(_ event: RemoteSessionFollower.Event, host: String) {
        switch event {
        case .status(let text):
            statuses[host] = text
        case .connected(let skew):
            // 시계가 이만큼 어긋나면 모든 세션이 가려진다: 노치는 최근 작업만 보여 준다.
            statuses[host] = skew == 0 ? L("연결됨", "Connected")
                : L("연결됨 · 호스트 시계 \(Int(abs(skew)))초 차이 보정", "Connected · host clock \(Int(abs(skew)))s off, corrected")
        case .agentRunning(let running):
            if running { hostsWithCodex.insert(host) } else { hostsWithCodex.remove(host) }
        case .sessionFile:
            // 방금 시작한 세션을 위해 10초 스캔을 기다리지 않는다.
            CodexManager.shared.scanForSessions()
        case .stateFile:
            break
        case .dropped:
            // 더 들어올 줄이 없다. 행이 working으로 보이지 않게 한다. 폴더는
            // 다음 시도를 위해 남겨 둔다.
            emptyMirror(host, keepFolder: true)
        }
    }

    /// 호스트의 세션을 먼저 지운다: 다음 스캔으로 미루면 워처가 삭제된 파일을 붙들고 있게 된다.
    private func emptyMirror(_ host: String, keepFolder: Bool) {
        hostsWithCodex.remove(host)
        CodexManager.shared.removeRemoteSessions(host: host)
        let directory = CodexSession.remoteMirrorRoot.appendingPathComponent(host, isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
        if keepFolder { try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
    }
}
