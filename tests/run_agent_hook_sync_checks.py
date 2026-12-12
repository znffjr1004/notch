"""Run the real CodexManager.codexExecutableURL / app-server PATH lines / removePermissionHook / setTrackingEnabled
and ClaudeCodeManager.syncHooks against fake homes and scratch settings files. Real files are never touched.
"""
from pathlib import Path
import json
import os
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
claude = (root / 'ClangNotch/Core/ClaudeCode/ClaudeCodeManager.swift').read_text()
codex = (root / 'ClangNotch/Core/Codex/CodexManager.swift').read_text()


def method(source, head):
    start = source.index(head)
    end = source.index('\n    }\n', start) + len('\n    }\n')
    return source[start:end].replace('private func', 'func', 1)


def fail(message):
    print('FAIL: ' + message)
    sys.exit(1)


start = claude.index('    private static let attentionNotificationTypes: Set<String> = [')
types = claude[start:claude.index(']', start) + 1].replace('private static', 'static')
env_start = codex.index('        var environment = ProcessInfo.processInfo.environment')
env_end = codex.index('        process.environment = environment\n', env_start) + len('        process.environment = environment\n')

# 시작할 때 Codex 가 꺼져 있으면 훅을 뺀다: init 은 통째로 돌릴 수 없어 그 분기만 본다.
init = codex[codex.index('        if AppSettings.shared.showSourceCodex {\n            startSessionScanning()'):]
if not re.match(r'        if AppSettings\.shared\.showSourceCodex \{\n            startSessionScanning\(\)\n'
                r'            startRateLimitRefreshing\(\)\n        \} else \{\n            removePermissionHook\(\)\n', init):
    fail('CodexManager.init must call removePermissionHook() when Codex is off')

swift = f'''import Foundation
enum DemoMode {{ static var isActive = false }}
func debugLog(_ m: @autoclosure () -> String) {{}}
final class AppSettings {{
    static let shared = AppSettings()
    var showSourceClaudeCode = true
    var hookPort = 4318
    var experimentalClaudeNextStepAnswers = true
}}
final class ClaudeCodeManager {{
    let claudeDir: URL
    init(_ directory: URL) {{ claudeDir = directory }}
{types}
{method(claude, '    func syncNextStepHook() {')}
{method(claude, '    func syncHooks() {')}
}}
struct CodexState {{}}
struct CodexRateLimits {{}}
final class CodexManager {{
    let codexDir: URL
    var scans = 0
    var availableSessions: [Int] = [1]
    var selectedSession: Int? = 1
    var state = CodexState()
    var sessionStates: [String: Int] = [:]
    var sessionActivityCache: [String: Int] = [:]
    var lastActivityTime = Date()
    var rateLimits = CodexRateLimits()
    var primaryRateLimitUpdatedAt = Date()
    var secondaryRateLimitUpdatedAt = Date()
    var nextRateLimitRefreshAt: Date? = nil
    init(_ directory: URL) {{ codexDir = directory }}
    func startSessionScanning() {{ scans += 1 }}
    func startRateLimitRefreshing() {{}}
    func stopWatching() {{}}
{method(codex, '    private func codexExecutableURL() -> URL? {')}
{method(codex, '    private func removePermissionHook() {')}
{method(codex, '    func setTrackingEnabled(_ enabled: Bool) {')}
}}
@main struct Main {{
    static func main() {{
        let a = CommandLine.arguments
        switch a[1] {{
        case "find":
            print(CodexManager(URL(fileURLWithPath: "/")).codexExecutableURL()?.path ?? "nil")
        case "path":
            let executableURL = URL(fileURLWithPath: "/fake/node/bin/codex")
            let process = Process()
{codex[env_start:env_end]}            print(process.environment?["PATH"] ?? "nil")
        case "claude":
            AppSettings.shared.showSourceClaudeCode = a[2] == "on"
            if a[3] == "demo" {{ DemoMode.isActive = true }}
            if a[3] == "badport" {{ AppSettings.shared.hookPort = 70000 }}
            ClaudeCodeManager(URL(fileURLWithPath: a[4])).syncHooks()
        default:
            if a[3] == "demo" {{ DemoMode.isActive = true }}
            let manager = CodexManager(URL(fileURLWithPath: a[4]))
            manager.setTrackingEnabled(a[2] == "on")
            print("scans=\\(manager.scans) sessions=\\(manager.availableSessions.count)")
        }}
    }}
}}
'''

hooks = ['ClangNotch/Core/ClaudeCode/ClaudeQuestionHooks.swift', 'ClangNotch/Core/ClaudeCode/ClaudeNotificationHooks.swift',
         'ClangNotch/Core/ClaudeCode/StatuslineBridge.swift', 'ClangNotch/Core/Permission/PermissionHooks.swift',
         'ClangNotch/Core/Permission/NextStepHooks.swift']

with tempfile.TemporaryDirectory() as tmp:
    tmp = Path(tmp)
    (tmp / 'main.swift').write_text(swift)
    binary = tmp / 'checks'
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', *[str(root / p) for p in hooks],
                    str(tmp / 'main.swift'), '-o', str(binary)], check=True)

    def run(*args, home=None):
        env = {'PATH': '/usr/bin:/bin:/usr/sbin:/sbin', 'HOME': str(tmp)}
        if home:
            env['CFFIXED_USER_HOME'] = str(home)
        result = subprocess.run([str(binary), *args], capture_output=True, text=True, env=env)
        if result.returncode != 0:
            fail(f'{args}: {result.stderr.strip()}')
        return result.stdout.strip()

    def tool(path):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text('#!/bin/sh\n')
        path.chmod(0o755)
        return str(path)

    # 1. Codex 실행 파일 찾기: 설치 도구 > 버전 관리자(새 Node 먼저) > ChatGPT 앱.
    nvm = tmp / 'nvm'
    for version in ['v9.11.2', 'v18.20.0', 'v20.1.0']:
        tool(nvm / f'.nvm/versions/node/{version}/bin/codex')
    if run('find', home=nvm) != str(nvm / '.nvm/versions/node/v20.1.0/bin/codex'):
        fail('the newest nvm Node wins (numeric order, v20 over v9)')
    volta = tmp / 'volta'
    expected = tool(volta / '.volta/bin/codex')
    tool(volta / '.nvm/versions/node/v20.1.0/bin/codex')
    if run('find', home=volta) != expected:
        fail('volta comes before nvm')
    fnm = tmp / 'fnm'
    tool(fnm / 'Library/Application Support/fnm/node-versions/v8.0.0/installation/bin/codex')
    expected = tool(fnm / 'Library/Application Support/fnm/node-versions/v22.3.0/installation/bin/codex')
    if run('find', home=fnm) != expected:
        fail('the newest fnm Node wins')
    local = tmp / 'local'
    expected = tool(local / '.local/bin/codex')
    tool(local / '.volta/bin/codex')
    if run('find', home=local) != expected:
        fail('the installer location comes first')
    empty = tmp / 'empty'
    empty.mkdir()
    found = run('find', home=empty)
    app = '/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex'
    if found not in ('nil', app, '/opt/homebrew/bin/codex', '/usr/local/bin/codex'):
        fail(f'with nothing in the home only system or ChatGPT app locations remain, got {found}')

    # 2. app-server 의 PATH 는 codex 폴더(=nvm 의 node 폴더)로 시작한다.
    path = run('path')
    if not path.startswith('/fake/node/bin:/usr/bin:/bin:/usr/sbin:/sbin:') or not path.endswith(':/opt/homebrew/bin:/usr/local/bin'):
        fail(f'app-server PATH puts the codex folder first, got {path}')

    # 3. syncHooks: 켜면 다섯 종류가 들어가고, 끄면 사용자 설정만 남는다.
    def markers(file):
        text = file.read_text()
        return len(re.findall(r'# ClangNotch', text)) + text.count(': ClangNotch statusline;')

    directory = tmp / 'claude'
    directory.mkdir()
    settings = directory / 'settings.json'
    original = {'customSetting': 'keep',
                'hooks': {'PreToolUse': [{'matcher': 'Bash', 'hooks': [{'type': 'command', 'command': 'echo custom'}]}],
                          'Stop': [{'hooks': [{'type': 'command', 'command': 'echo stop'}]}]},
                'statusLine': {'type': 'command', 'command': '~/bin/line.sh'}}
    settings.write_text(json.dumps(original))
    run('claude', 'on', '-', str(directory))
    installed = settings.read_text()
    for marker in ['# ClangNotch AskUserQuestion', ': ClangNotch statusline;']:
        if marker not in installed:
            fail(f'on installs {marker}')
    count = markers(settings)
    if count < 7:
        fail(f'on installs question x3, permission, notification, status line and next step, got {count}')
    before = settings.read_bytes()
    run('claude', 'off', 'demo', str(directory))
    run('claude', 'off', 'badport', str(directory))
    if settings.read_bytes() != before:
        fail('demo mode and an invalid port leave the file alone')
    run('claude', 'off', '-', str(directory))
    if json.loads(settings.read_text()) != original or markers(settings) != 0:
        fail(f'off leaves exactly the user settings, including the Stop hook: {settings.read_text()}')

    # 4. Codex 를 끄면 우리 권한 훅만 빠지고 상태가 비워진다. 다시 켜면 스캔(=훅 설치)이 돈다.
    codex_dir = tmp / 'codex'
    codex_dir.mkdir()
    hooks_file = codex_dir / 'hooks.json'
    mine = {'type': 'command', 'command': 'echo mine'}
    ours = {'type': 'command', 'command': 'curl -s http://127.0.0.1:4318/codex-hook # ClangNotch PermissionRequest'}
    hooks_file.write_text(json.dumps({'hooks': {'PermissionRequest': [{'hooks': [mine]}, {'hooks': [ours]}]}}))
    before = hooks_file.read_bytes()
    run('codex', 'off', 'demo', str(codex_dir))
    if hooks_file.read_bytes() != before:
        fail('demo mode leaves Codex hooks alone')
    if run('codex', 'off', '-', str(codex_dir)) != 'scans=0 sessions=0':
        fail('turning Codex off clears its sessions')
    if json.loads(hooks_file.read_text()) != {'hooks': {'PermissionRequest': [{'hooks': [mine]}]}}:
        fail(f'turning Codex off keeps only the user permission hook: {hooks_file.read_text()}')
    if run('codex', 'on', '-', str(codex_dir)) != 'scans=1 sessions=1':
        fail('turning Codex on starts scanning again')

print('PASS: Codex is found in nvm/volta/fnm, app-server PATH, syncHooks on/off/demo/bad port, Codex off removes only our hook')
