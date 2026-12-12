#!/usr/bin/env python3
"""입력을 붙잡는 이벤트 탭(.defaultTap)은 macOS가 끈 뒤 EventTapRecovery로만 다시 켠다.

손쉬운 사용 권한이 빠진 채 탭이 스스로 다시 켜지면 앱이 끝날 때까지 맥의 키보드와 마우스가 먹통이 된다
(업스트림 7a21927). 파일 단위로 본다: .defaultTap 과 tapDisabledByTimeout 을 함께 가진 파일은
EventTapRecovery.tapWasDisabled 를 써야 한다.
"""
import sys
from pathlib import Path

root = Path(__file__).resolve().parent.parent
offenders = [
    str(path.relative_to(root))
    for path in sorted((root / "ClangNotch").rglob("*.swift"))
    if ".defaultTap" in (text := path.read_text())
    and "tapDisabledByTimeout" in text
    and "EventTapRecovery.tapWasDisabled" not in text
]
if offenders:
    sys.exit("FAIL: event taps re-enabled without EventTapRecovery: " + ", ".join(offenders))
print("PASS: event taps re-enable only through EventTapRecovery")
