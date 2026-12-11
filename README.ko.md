<p align="center">
  <img src="icon.png" width="128" alt="ClangNotch 아이콘">
</p>

<h1 align="center">ClangNotch</h1>

<p align="center">
  <a href="README.md">English</a> · 한국어
</p>

<p align="center">
  Claude Code와 Codex가 일하는 걸 맥 노치에서.
</p>

<p align="center">
  <img src="assets/demo-both.webp" width="100%" alt="Claude Code와 Codex가 함께 작업: 질문에 노치에서 답하고 완료까지">
</p>

<p align="center">
  <img src="assets/demo-claude.webp" width="49%" alt="Claude Code 작업 중 → 질문 → 완료">
  <img src="assets/demo-codex.webp" width="49%" alt="Codex 작업 중 → 질문 → 완료">
</p>

---

ClangNotch는 노치에 붙어서 코딩 에이전트가 지금 무슨 도구를 돌리는지, 응답이 끝났는지, 내 답을 기다리는지 보여 줍니다. Claude Code와 Codex가 원래 남기는 세션 파일을 읽기 때문에 따로 설정하지 않아도 됩니다.


## 설치

미리 빌드해 둔 배포판은 없습니다. 소스에서 빌드한 뒤([빌드](#빌드) 참고) `ClangNotch.app`을 응용 프로그램 폴더로 복사합니다.

macOS 14.2 이상이 필요합니다. 노치가 없는 맥이나 설정 › 노치에서 고른 모니터에서는 화면 위쪽에 같은 모양으로 뜹니다.

이 맥에서만 쓰는 서명으로 빌드한 앱은 다시 빌드할 때마다 macOS가 새 앱으로 봅니다. 그래서 새 빌드를 설치하면 손쉬운 사용·Bluetooth 권한을 다시 허용해야 할 수 있습니다.

## 기능

**에이전트**

- Claude Code(CLI, 데스크톱 앱, VS Code)와 Codex(CLI, 데스크톱 앱)의 실시간 상태. `~/.claude/projects`와 `~/.codex/sessions`를 읽음
- 닫힌 노치에 지금 도는 도구 표시, 턴이 끝나면 체크 표시와 함께 Done
- 끝나면 마지막 답변 첫 줄과 걸린 시간이 내려오고, 터미널 열기·GUI 열기로 그 세션이 도는 터미널 탭이나 앱으로 바로 이동. Orca에서는 그 세션의 터미널 탭으로 전환
- 권한 요청과 `AskUserQuestion` 질문에 노치에서 바로 답하기. **항상 허용**을 누르면 Claude Code가 그 요청에 제안한 규칙도 저장해 다음부터 묻지 않음(Claude만). 30초 안에 답하지 않으면 에이전트 자체 창으로 넘어감. Codex 질문은 노치에 띄우고 답은 Codex에서
- 어디서든 **⌃⌥⌘J**를 누르면 권한이나 답을 기다리는 세션의 터미널로 이동. 다시 누르면 다음 세션. 손쉬운 사용 권한이 필요 없고, 설정 › 에이전트에서 끌 수 있음
- 답을 기다리는 세션은 3·5·10분마다 다시 알림. 완료음·대기음은 화면이 잠겨 있으면 끔
- 저장소별 세션 목록. git 워크트리(`.claude/worktrees/…`, `.worktrees/…`)의 세션은 원래 저장소 아래로 모임. 줄마다 브랜치(브랜치를 모르면 워크트리 폴더 이름)와, 브랜치 이름에 든 Jira 키(`APTS-1234` 등) 칩을 표시
- 세션을 누르면 세션 화면이 열려 단계별 진행과 파일 변경 내용이 보이고, 거기서 그 세션의 터미널이나 앱으로 이동. 세션을 우클릭하면 세션 ID 복사, 소리 끄기. Claude 세션은 다음 명령까지 숨기기도 되고, 이 맥의 터미널에서 도는 세션이면 세션 종료도 가능
- Claude가 띄운 서브에이전트도 세션 아래에 따로 보임. Codex 세션은 Codex 앱의 스레드 이름으로 보임
- 세션 화면 위쪽에 컨텍스트 사용량 막대. 자동 압축이 가까우면 "곧 압축될 수 있음"을 표시
- Claude와 Codex의 5시간·주간 사용량. Claude 사용량은 기본 꺼짐이라 설정 › 에이전트에서 켜야 함
- SSH 호스트에서 도는 Claude Code 세션: 리눅스·맥은 훅과 역방향 터널, 윈도우는 대화 기록을 읽어 옴
- SSH 호스트에서 도는 Codex 세션: 리눅스·맥·윈도우 (호스트의 세션 기록을 읽어 옴, 호스트에 설치하는 것 없음)
- 실험 기능(기본 꺼짐): Codex의 선택지 질문과 Claude의 다음 단계 상자에 노치에서 답하기

<p align="center">
  <img src="assets/demo-ssh.webp" width="80%" alt="SSH 호스트의 Claude Code 세션이 로컬 세션 옆에 보이고, 질문에 노치에서 답한 뒤 완료">
</p>

**탭**

펼친 노치에는 Agents, Shelf, Volume, Battery, Keyboard 탭이 최대 다섯 개 있습니다. Agents·Shelf는 늘 있고 Battery는 기본으로 켜져 있으며, Volume·Keyboard는 설정에서 켜야 보입니다. 탭 순서는 설정 › 노치에서 바꿉니다.

- 선반(Shelf): 파일을 노치에 끌어다 놓아 두고, 필요할 때 다른 앱으로 다시 끌어냄. 파일을 복사하지 않고 위치만 기억하며, 없어진 파일은 흐리게 표시. 누르면 Finder에서 보여 주고, 우클릭으로 하나씩 빼거나 모두 비우기 버튼으로 한 번에 비움
- 앱별 볼륨 제어(기본 꺼짐, 오디오 캡처 권한 필요)
- 맥, 블루투스 기기(서드파티 헤드셋·키보드 포함), 아이폰·아이패드 배터리. 기기 줄을 우클릭해 헤더에 표시하거나 닫힌 노치 순위를 정함
- 순위를 정한 기기가 20% 아래로 떨어지면(충전 중이면 빼고) 닫힌 노치 날개에 표시. 왼쪽에 기기, 오른쪽에 배터리. 기기별로 끌 수 있음
- 키보드 잠금과 키 입력 테스트(기본 꺼짐, 손쉬운 사용 권한 필요)

<p align="center">
  <img src="assets/demo-lowbattery.webp" width="60%" alt="닫힌 노치 날개에 뜬 아이폰 12%, 이어서 배터리 탭">
</p>

펼친 노치에서는 ⌘1~⌘5로 탭을 옮깁니다(손쉬운 사용 권한 필요).

**네트워크**

- 테더링: 집·회사처럼 저장한 장소에서 맥이 아이폰 개인용 핫스팟에 붙어 있으면 노치가 Wi-Fi로 바꾸라고 알림. 통신사 상관없음. 장소는 설정 › 네트워크에서 저장
- SKT 가입자 한정, 기본 꺼짐: 요금제에서 공유해 줄 수 있는 데이터(통합공유 데이터) 남은 양을 T world 계정에서 읽어, 테더링 중에 메뉴 막대 팝오버에 표시

**볼륨·밝기와 미디어**

볼륨·밝기 키를 누르면 시스템 표시 대신 ClangNotch 조절창이 메뉴 막대 아래 왼쪽·가운데·오른쪽 중 고른 자리에 뜹니다. 기본으로 켜져 있고 손쉬운 사용 권한이 필요합니다.

- 볼륨을 못 바꾸는 출력(HDMI·DisplayPort 모니터 스피커)도 볼륨 키로 줄임. 화면 공유에 소리가 섞이는 앱은 빼 둘 수 있음
- MonitorControl·Lunar·BetterDisplay로 외부 모니터 밝기를 조절한다면, 그 모니터가 연결돼 있는 동안 밝기 키를 그 앱으로 넘길 수 있음

<p align="center">
  <img src="assets/demo-osd.webp" width="60%" alt="노치 아래에 뜨는 볼륨·밝기 조절창">
</p>

음악이나 영상이 재생되면 닫힌 노치 왼쪽에 앨범 그림, 오른쪽에 소리에 맞춰 움직이는 음파가 뜹니다. 곡이 시작되면 플레이어 카드가 내려오고, 진행 막대와 이전·재생·다음, 출력 장치 선택이 있습니다. 카드를 핀으로 고정하면 계속 떠 있고, 원하는 곳으로 끌어 옮길 수 있습니다.

<p align="center">
  <img src="assets/demo-media.webp" width="80%" alt="노치에서 내려오는 플레이어 카드, 닫힌 노치의 앨범 그림과 음파, 핀으로 고정해 끌어 옮긴 카드">
</p>

에어팟이나 블루투스 헤드셋을 연결하면 노치에서 배터리 카드가 내려옵니다. 에어팟은 케이스를 열 때 바로 뜨고, 뚜껑을 닫으면 접힙니다. 한쪽을 케이스에서 꺼내면 유닛마다 배터리가 따로 보이고, 한쪽만 끼면 착용한 쪽 유닛만 보입니다. 에어팟 맥스는 머리에 쓸 때 뜨고 벗으면 접힙니다.

<p align="center">
  <img src="assets/demo-airpods.webp" width="60%" alt="에어팟 프로: 케이스를 열고, 한쪽을 꺼내고, 뚜껑을 닫으면 카드가 접힘. 이어서 에어팟 맥스 카드">
</p>

에어팟·헤드셋·맥 배터리가 부족해지면 카드가 20%에서 한 번, 10%에서 한 번 더 내려옵니다. 맥은 쓰고 있는 모델 그림으로 그려집니다.

<p align="center">
  <img src="assets/demo-macbattery.webp" width="60%" alt="20%에서, 이어서 10%에서 노치에서 내려오는 맥북 프로 배터리 부족 카드">
</p>

**노치와 설정**

- 커서를 올리기만 해서는 노치가 열리지 않음. 눌러야 열리고, 바깥을 누르면 닫힘. 닫힌 노치 날개에 커서를 올리면 날개가 메뉴 막대 쪽으로 옅어지고, 클릭은 그 아래 메뉴 막대로 감
- 노치를 띄울 화면: 자동(맥북 노치 우선) 또는 직접 고른 모니터
- 노치 색: 배경 따라·자동·라이트·다크, 바탕화면 사진에서 색 가져오기·스포이드
- 열릴 때·끝날 때 햅틱, 드롭다운이 떠 있는 시간, 전체 화면에서도 표시
- 배터리로 쓸 때 글로우를 줄이는 배터리 절약 모드
- 메뉴 막대 아이콘(기본 꺼짐): 세션 수, 키보드 잠금, Claude·Codex 사용량, SKT 공유 데이터, 설정
- 설정 검색

앱 화면은 시스템 언어를 따릅니다. 한국어 시스템이면 한국어, 그 밖에는 영어입니다. 직접 고르려면 **설정 › 일반 › 표시 언어**에서 바꿉니다.

## 권한

| 권한 | 쓰는 곳 |
|---|---|
| 손쉬운 사용 | 볼륨·밝기 키, 키보드 잠금, 키 입력 테스트, ⌘1~⌘5 탭 전환, 시스템 표시 옮기기 |
| Bluetooth | 에어팟과 블루투스 기기 배터리, 에어팟 케이스 열림 감지 |
| 로컬 네트워크 | Wi-Fi로 아이폰·아이패드 배터리 읽기 |
| 알림 | 배터리 부족 알림 |
| 위치 | Wi-Fi 이름 읽기(macOS가 위치 권한 없이는 안 알려 줌), 저장한 테더링 장소에 있는지 확인 |
| 오디오 캡처 | 앱별 볼륨, 닫힌 노치의 음파 |
| 자동화(Terminal) | 세션이 도는 탭으로 이동. Terminal에서 도는 세션일 때만 |

설정에서 Claude Code나 Codex를 켜 두면, 앱이 시작할 때 `~/.claude/settings.json`과 `~/.codex/hooks.json`에 훅을 추가합니다. 원래 파일은 처음 한 번 백업해 둡니다(`*.clangnotch-*-bak`). Codex는 새 훅을 `/hooks`에서 한 번 신뢰해야 실행합니다.

아이폰·아이패드 배터리를 보려면 [libimobiledevice](https://libimobiledevice.org)가 필요합니다. Battery 탭의 설치 버튼을 누르면 터미널에서 `brew install libimobiledevice`를 실행합니다.

## 빌드

빌드에는 Xcode와 Rust가 필요합니다. Xcode 빌드가 `core/`의 Rust 코어도 함께 빌드합니다.

```bash
brew install rustup && rustup default stable && rustup target add aarch64-apple-darwin x86_64-apple-darwin
git clone https://github.com/znffjr1004/notch.git
cd notch
xcodebuild -project ClangNotch.xcodeproj -scheme ClangNotch -configuration Release build
```

빌드 전에 프로젝트의 Signing 설정에서 본인 개발 팀으로 바꿔 주세요. 서명 인증서가 없으면 이 맥에서만 쓰는 서명으로 빌드합니다. 앱은 `build/Build/Products/Release/ClangNotch.app`에 생깁니다.

```bash
xcodebuild -project ClangNotch.xcodeproj -scheme ClangNotch -configuration Release -derivedDataPath build \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER= build
```

`xcodebuild`가 Xcode가 필요하다고 하면 먼저 Xcode를 가리키게 합니다: `sudo xcode-select -s /Applications/Xcode.app`.

전체 검사는 `python3 tests/run_standalone_checks.py`로 돌립니다.

## 라이선스

[MIT](LICENSE)
