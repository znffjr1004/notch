"""기록이 읽는 대화 파일 찾기(`SessionArchive`), 완료 기록(`AgentActivityLog`), 줄을 눌러 갈 곳(`ResumePlace`)을 임시 홈 폴더에서 돌린다. 매니저에서는 파일을 읽는 함수만 잘라 온다."""
from pathlib import Path
import re
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
claude = (root / 'ClangNotch/Core/ClaudeCode/ClaudeCodeManager.swift').read_text()
codex = (root / 'ClangNotch/Core/Codex/CodexManager.swift').read_text()

def member(source, head, end='\n    }\n'):
    start = source.rindex('\n', 0, source.index(head)) + 1
    return re.sub('^    (nonisolated |private )*', '    ', source[start:source.index(end, start) + len(end)])

def block(path, head):
    source = (root / path).read_text()
    start = source.index(head)
    return source[start:source.index('\n}\n', start) + 3]

managers = 'import Foundation\nimport SQLite3\nfunc L(_ korean: String, _ english: String) -> String { korean }\nfunc debugLog(_ message: @autoclosure () -> String) {}\nenum DemoMode { static let isActive = false }\nenum ClaudeCodeManager {\n' \
    + ''.join(member(claude, head) for head in ['struct ProjectFolder', 'static func projectFolders(', 'struct Transcript:',
                                                'static func transcripts(', 'static func sessionTitle(', 'static func latestTitle(',
                                                'static func extractCwd(']) \
    + '}\nenum CodexManager {\n' \
    + member(codex, 'static let iso8601Formatter', '\n    }()\n').replace('    static', '    nonisolated(unsafe) static', 1) \
    + ''.join(member(codex, head) for head in ['static func stateNames(', 'static func parseSessionFromFile(',
                                               'static func readFirstJSONLRecord(']) + '}\n' \
    + block('ClangNotch/Core/AgentActivity/AgentActivityFeed.swift', 'struct SessionEvent') \
    + block('ClangNotch/Core/Usage/StatisticsFeed.swift', 'enum DayKey')

with tempfile.TemporaryDirectory(prefix='clangnotch-session-archive-') as folder:
    extracted, binary = Path(folder) / 'Managers.swift', Path(folder) / 'checks'
    extracted.write_text(managers)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    *[str(root / 'ClangNotch' / name) for name in [
                        'Core/AgentActivity/SessionArchive.swift', 'Core/AgentActivity/ActivityEvents.swift',
                        'Core/AgentActivity/ConversationLine.swift', 'Core/AgentActivity/AgentActivityLog.swift',
                        'Core/Coordinators/ResumePlace.swift', 'Core/Usage/TokenLedger.swift', 'Models/CodexModels.swift', 'Models/ClaudeCodeModels.swift',
                        'Models/AgentInputModels.swift', 'Models/JSONLLineBuffer.swift',
                        'Core/Coordinators/SessionAppLauncher.swift', 'Core/Coordinators/SessionAppResolver.swift',
                        'Core/ClaudeCode/SessionLifecycle.swift']],
                    str(extracted), str(root / 'tests/SessionArchiveChecks.swift'), '-lsqlite3', '-o', str(binary)], check=True)
    subprocess.run([str(binary)], check=True, timeout=60)
