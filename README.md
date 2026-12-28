<p align="center">
  <img src="icon.png" width="128" alt="ClangNotch 아이콘">
</p>

<h1 align="center">ClangNotch</h1>

<p align="center">
  Claude Code와 Codex가 일하는 모습을 맥 노치에서 봅니다.
</p>

<p align="center">
  <img src="assets/agents-closed.webp" width="500" alt="닫힌 노치: 왼쪽은 Codex가 생각 중, 오른쪽은 Claude가 Bash 실행 중">
</p>

<p align="center">
  <img src="assets/agents-question.webp" width="49%" alt="노치에서 내려온 Claude 질문 드롭다운">
  <img src="assets/agents-done.webp" width="49%" alt="턴이 끝나면 내려오는 완료 드롭다운">
</p>

---

ClangNotch는 노치에 붙어서 코딩 에이전트가 얼마나 일하고 있는지, 답이 끝났는지, 내 대답을 기다리는지 보여 줍니다. Claude Code와 Codex가 원래 남기는 세션 파일을 읽으므로 따로 설정할 것이 없습니다.

이 저장소는 [Clang_error/clangnotch](https://github.com/Clang-error/clangnotch)를 바탕으로 개인 작업 흐름에 맞게 고친 버전입니다. 세션을 작업(티켓) 단위로 묶고, 파일 선반을 넣고, 클립보드·속도 측정·사이드카와 앱 안 자동 업데이트는 뺐습니다. 업스트림 수정은 골라서 옮겨 옵니다.

## 설치

배포 파일이 없으므로 직접 빌드합니다. 필요한 것:

- macOS 14.2 이상 (노치가 없는 맥에서는 화면 위쪽에 같은 모양으로 뜹니다)
- Xcode (설치하고 한 번 열어 둡니다)
- Rust: `brew install rustup && rustup default stable`

```bash
git clone https://github.com/znffjr1004/notch.git
cd notch
./tools/install.sh
```

빌드해서 응용 프로그램 폴더에 넣고 실행합니다. 켜져 있던 ClangNotch는 끄고, 이전 앱은 휴지통으로 옮깁니다. 새 버전을 쓸 때는 받아 둔 폴더에서 `git pull && ./tools/install.sh`를 실행합니다.

macOS는 앱을 서명한 인증서로 권한을 기억합니다. 고정된 인증서가 없으면 ad-hoc으로 서명하므로, 설치할 때마다 손쉬운 사용 권한과 키체인 허용을 다시 줘야 합니다. 이를 피하려면 키체인 접근의 인증서 지원 > 인증서 생성에서 이름 `ClangNotch Local`, 유형 코드 서명으로 하나 만들어 두세요. 있으면 스크립트가 그것으로 서명합니다.

## 에이전트

- Claude Code(CLI, 데스크톱 앱, VS Code·Cursor·Zed·IntelliJ 같은 에디터 안 세션)와 Codex(CLI, 데스크톱 앱)의 상태를 실시간으로 표시. `~/.claude/projects`와 `~/.codex/sessions`를 읽음
- 닫힌 노치 날개에 일하는 에이전트의 아이콘과 걸린 시간 표시. 지금 도는 도구는 노치를 열면 세션 줄에 있음. 턴이 끝나면 체크 표시와 함께 Done. 서브에이전트는 날개에 작은 아이콘으로 붙음
- Claude가 백그라운드 셸이나 Monitor를 돌리는 동안은 완료를 미루고 날개에 Shell로 표시
- 턴이 끝나면 세션 이름, 마지막 답 첫 줄, 걸린 시간이 드롭다운으로 내려옴. 터미널 열기·GUI 열기로 그 세션이 도는 터미널 탭이나 앱으로 바로 이동
- 권한 요청과 `AskUserQuestion` 질문에 노치에서 바로 답하기. 권한 드롭다운에는 항상 허용이 있고, 위험해 보이는 명령(받은 스크립트 실행, sudo, 비밀 정보 접근)은 표시를 붙이며 긴 명령은 끝까지 펼쳐 본 뒤에 허용
- 마지막 답이 질문으로 끝나면 확인 필요 드롭다운과 NEEDS YOU 카드로 알림
- 답을 기다리는 세션은 3·5·10분마다 다시 알림. 화면이 잠겨 있으면 효과음은 끔
- ⌃⌥⌘J로 권한·질문을 기다리는 세션의 터미널로 이동. 누를 때마다 다음 세션
- `claude -p`나 Agent SDK로 띄운 헤드리스 실행은 목록과 완료 알림에서 뺌
- Claude와 Codex의 5시간·주간 사용량과, 지금 속도면 리셋 때 몇 %일지 예측

<p align="center">
  <img src="assets/agents-sessions.webp" width="100%" alt="펼친 노치의 세션 목록과 세션 화면">
</p>

**세션 목록과 세션 화면**

- 세션을 작업 단위로 묶음. 브랜치에 티켓 키가 있으면 티켓별로, 없으면 저장소별로 모이고, 브랜치와 Jira 키를 칩으로 표시
- 세션마다 모델 배지와 열리는 곳(Terminal, Claude app 등) 칩. 행을 누르면 그 세션의 터미널로 바로 이동
- 아직 결과를 안 본 세션은 확인 필요로, 확인한 세션은 저장소별 '지난 세션'으로 접힘
- 행을 우클릭하면 세션 내용 보기, 이 세션 소리 끄기, 다음 명령까지 숨기기, 세션 종료
- 세션 화면에는 단계별 도구 실행과 파일 변경, 위쪽에 컨텍스트 사용량 막대(자동 압축 기준). 압축이 가까우면 "곧 압축될 수 있음" 표시

**기록과 통계**

- 기록: 최근 30일 동안 세션에서 일어난 일(시작, 완료, 질문, 빌드·테스트 결과)을 날짜별로. 줄을 누르면 목록에 있는 세션은 세션 화면이, 끝난 세션은 터미널이 열려 대화를 이어 감(`claude --resume`, `codex resume`). 새 터미널은 설정에서 고른 앱에, 못 열면 기본 터미널에 뜸
- 통계: 날짜별 토큰, 일한 시간과 세션 수, 프로젝트별 비중, 바쁜 시간대
- 대화 파일은 두 화면을 보는 동안에만 읽음. 헤드리스 실행은 기록에서 빠지고, 쓴 토큰은 통계에 들어감

**SSH 원격 세션**

SSH로 접속하는 다른 컴퓨터의 세션도 노치에 띄웁니다. 설정 › 에이전트에서 호스트를 추가하며 기본은 꺼져 있습니다.

- Claude Code: 리눅스·맥은 그 컴퓨터에 훅 스크립트를 넣고 역방향 터널로 받음(질문에 노치에서 답하기 가능). 윈도우나 훅을 못 넣는 컴퓨터는 대화 기록만 읽음
- Codex: 리눅스·맥·윈도우. 그 컴퓨터에는 아무것도 설치하지 않고 세션 기록만 읽음

<p align="center">
  <img src="assets/agents-ssh.webp" width="640" alt="SSH 호스트(build-box)의 Claude 세션 질문을 노치에서 답하는 모습">
</p>

## 노치 탭

노치 가운데를 누르면 펼쳐지고, 바깥을 누르면 닫힙니다. 아래 캡슐 독에서 탭을 고르며, 펼친 상태에서는 ⌘1부터 차례로 탭을 옮깁니다. 탭은 설정 > 노치에서 순서를 바꾸고, 눈 단추로 숨길 수 있습니다. 숨긴 탭은 독의 ⋯를 누르면 나옵니다.

<p align="center">
  <img src="assets/tools.webp" width="100%" alt="볼륨, 배터리, 키보드 탭">
</p>

- **Agents**: 세션 목록과 사용량
- **Shelf**: 파일을 노치로 끌어다 놓아 잠시 두었다가 다시 끌어내 씀. Finder에서 보기, 선반에서 빼기
- **Volume**: 앱별 볼륨
- **Battery**: 맥, 블루투스 기기(서드파티 헤드셋·키보드 포함), 아이폰·아이패드 배터리. 기기를 우클릭해 헤더에 표시하거나 닫힌 노치 순위를 정함
- **Keyboard**: 키보드 잠금과 키 입력 테스트

순위를 정한 기기가 20% 아래로 떨어지면(충전 중이면 빼고) 닫힌 노치 날개에 기기와 배터리가 뜹니다.

<p align="center">
  <img src="assets/lowbattery.webp" width="500" alt="닫힌 노치 날개에 뜬 아이폰 12%">
</p>

## 볼륨·밝기 조절창

켜면 볼륨·밝기 키를 누를 때 macOS 표시 대신 노치 아래에 ClangNotch 조절창이 뜹니다.

- HDMI·DisplayPort 모니터 스피커처럼 macOS가 볼륨을 못 바꾸는 출력도 볼륨 키로 줄임. 화면 공유에 소리가 섞이는 앱은 빼 둘 수 있음
- MonitorControl·Lunar·BetterDisplay로 외부 모니터 밝기를 조절한다면 밝기 키를 그 앱에 넘길 수 있음

<p align="center">
  <img src="assets/osd.webp" width="320" alt="노치 아래 볼륨 조절창과 밝기 조절창">
</p>

## 지금 재생

음악이나 영상이 재생되면 닫힌 노치 왼쪽에 앨범 그림, 오른쪽에 소리에 맞춰 움직이는 음파가 뜹니다. 곡이 시작되면 플레이어 카드가 내려오고 진행 막대, 이전·재생·다음, 출력 장치 선택이 있습니다. 카드를 핀으로 고정하면 계속 떠 있고 원하는 곳으로 끌어 옮길 수 있습니다.

<p align="center">
  <img src="assets/media.webp" width="500" alt="닫힌 노치의 앨범 그림과 음파, 그리고 플레이어 카드">
</p>

## 에어팟과 맥 배터리

에어팟이나 블루투스 헤드셋을 연결하면 노치에서 배터리 카드가 내려옵니다. 에어팟은 케이스를 열 때 바로 뜨고 뚜껑을 닫으면 접힙니다. 한쪽을 꺼내면 유닛마다 배터리가 따로 보이고, 에어팟 맥스는 머리에 쓸 때 뜹니다.

<p align="center">
  <img src="assets/airpods.webp" width="800" alt="에어팟 프로 카드와 에어팟 맥스 카드">
</p>

맥 배터리가 20%, 10%가 되면 같은 카드가 쓰고 있는 맥 모델 그림으로 한 번씩 내려옵니다.

<p align="center">
  <img src="assets/macbattery.webp" width="400" alt="맥북 프로 배터리 20% 카드">
</p>

## 테더링

집·회사처럼 저장해 둔 장소에서 맥이 아이폰 개인용 핫스팟에 붙어 있으면 노치가 Wi-Fi로 바꾸라고 알려 줍니다. 통신사와 상관없습니다. 장소는 설정 › 네트워크에서 추가합니다.

SKT 가입자는 요금제에서 나눠 쓸 수 있는 데이터(통합공유 데이터) 남은 양을 T world 계정에서 읽어 메뉴 막대에 표시할 수 있습니다. 기본은 꺼져 있습니다.

<p align="center">
  <img src="assets/tether.webp" width="500" alt="집에서 아이폰 테더링 중이라고 알리는 드롭다운">
</p>

## 노치와 설정

- 노치를 띄울 화면 선택(기본은 맥북 노치 우선)
- 리퀴드 글래스 재질(틴트·맑은 유리)과 투명도, 열린 노치 위쪽 띠
- 노치 색: 배경 따라·자동·라이트·다크, 바탕화면 사진에서 색 가져오기, 스포이드
- 노치에 가려진 메뉴 막대 아이콘 보이기: 날개 위에 커서를 올리면 날개가 옅어지고 클릭은 아래 메뉴 막대로 감
- 열릴 때·끝날 때 햅틱, 드롭다운 머무는 시간, 전체 화면 앱 위에서도 표시
- 배터리로 쓸 때 글로우를 줄이는 배터리 절약 모드
- 메뉴 막대 아이콘(세션 수, 키보드 잠금, 설정)
- 표시 언어: 기본은 시스템 언어를 따르고, 설정 › 일반에서 한국어·English를 고를 수 있음

**실험 기능** (설정 › 실험 기능, 다른 앱의 내부 동작에 기대므로 그 앱이 업데이트되면 안 될 수 있음)

- Codex 앱과 터미널 Codex(Plan 모드)가 선택지로 물으면 노치에서 답하기
- Claude 앱의 다음 단계 상자에 노치에서 답하기
- 닫힌 노치의 Claude 아이콘에 하는 일에 따라 모자 씌우기

## 권한

| 권한 | 쓰는 곳 |
|---|---|
| 손쉬운 사용 | 볼륨·밝기 키, 키보드 잠금, 시스템 표시 옮기기 |
| 알림 | 배터리 부족 알림 |
| 위치 | Wi-Fi 이름 읽기(macOS가 위치 권한 없이는 알려 주지 않음). 테더링 장소 확인 |
| 오디오 캡처 | 앱별 볼륨, 소리에 맞춰 움직이는 음파 |
| 자동화(Terminal) | 세션이 도는 탭으로 이동. Terminal에서 도는 세션일 때만 |

노치에서 승인하기를 쓰면 `~/.claude/settings.json`과 `~/.codex/hooks.json`에 훅이 추가되고 원래 파일은 백업해 둡니다. Codex는 새 훅을 `/hooks`에서 한 번 신뢰해야 실행합니다. 설정에서 에이전트를 끄면 넣었던 훅을 다시 뺍니다.

아이폰·아이패드 배터리를 보려면 [libimobiledevice](https://libimobiledevice.org)가 필요합니다. Battery 탭의 설치 버튼을 누르면 터미널에서 Homebrew와 libimobiledevice를 설치합니다.

## 개발

검사는 스크립트 하나로 돌립니다.

```bash
python3 tests/run_standalone_checks.py
```

README 스크린샷은 실제 데이터를 읽지 않는 데모 모드로 찍습니다. 가상의 세션·기기·곡이 정해진 순서대로 움직입니다.

```bash
open ClangNotch.app --args --demo --demo-scene both
# 장면: claude, codex, both, ssh, many, tools, airpods, airpodslid, airpodslow,
#       media, osd, lowbattery, tether, macbattery
```

## 라이선스

[MIT](LICENSE). 원작 [Clang_error/clangnotch](https://github.com/Clang-error/clangnotch).
