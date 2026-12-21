<img src="docs/brand/PaceLeft_App_Icon.png" width="96" alt="PaceLeft 앱 아이콘">

# PaceLeft

**남은 만큼, 내 페이스대로.** Claude Code, Codex, Grok 구독 한도가 얼마나 남았는지, 언제 리셋되는지, 고르게 쓰는 속도보다 빨리 쓰고 있는지를 Mac 메뉴 막대와 iPhone 앱, 위젯에서 보여 줍니다.

[English](README.md)

<img src="docs/images/iphone.png" width="280" alt="샘플 데이터를 표시한 iPhone의 PaceLeft: 개인용과 회사용 Claude 계정의 5시간, 주간 게이지">

*샘플 데이터입니다.*

## 기능

- **5시간, 주간 한도**: Claude Code와 Codex는 5시간과 주간, Grok은 주간 한도의 남은 비율과 리셋까지 남은 시간을 보여 줍니다.
- **페이스**: 게이지의 눈금은 리셋까지 고르게 썼다면 지금 남아 있을 양입니다. 빨간색은 그보다 빨리 쓰고 있다는 뜻입니다.
- **회사 계정과 개인 계정 구분**: 계정마다 카드, 이름, 기록이 따로 있습니다.
- **iPhone 앱과 위젯**: 값은 Mac에서 내 iCloud를 거쳐 옵니다. 보낼 계정과 표시할 계정을 직접 고릅니다.
- **로그인도 서버도 없음**: 비밀번호, 토큰, API 키를 요구하지 않습니다. 이미 쓰고 있는 명령줄 도구를 실행해 그 도구가 알려 주는 값을 읽습니다.
- 한국어와 영어를 지원합니다.

## 사용량을 읽는 방법

| 서비스 | Mac에서 읽는 곳 | 시점 |
|---|---|---|
| Claude Code | `claude -p "/usage"`, 선택 사항으로 [상태 표시줄](https://code.claude.com/docs/en/statusline) | 5분마다, 그리고 터미널에서 Claude Code를 쓰는 동안 |
| Codex | `codex app-server` ([문서](https://learn.chatgpt.com/docs/app-server)) | 5분마다 |
| Grok | `grok usage --json` | 10분마다 |

모두 모델 요청을 보내지 않으므로 확인하는 데 한도를 쓰지 않습니다. 자세한 방식과 각 서비스 약관에서 확인하지 못한 점은 [docs/provider-access.md](docs/provider-access.md)(영어)에 있습니다.

**알아 둘 점**

- Claude 값에는 `claude -p`와 데스크톱 앱을 포함해 계정에서 쓴 양이 모두 반영됩니다. 값을 읽으려면 로그인된 `claude` CLI 2.1.353 이상이 필요합니다.
- 표시하는 값은 각 서비스가 알려 주는 비율이며 토큰 수가 아닙니다.
- 위젯과 백그라운드 새로고침 시점은 iOS가 정하므로 iPhone 위젯이 Mac보다 늦을 수 있습니다.

## 설치

**[Mac용 PaceLeft 내려받기](https://github.com/leegeng/paceleft/releases/latest/download/PaceLeft.zip)** (macOS 14 이상)

압축을 풀고 `PaceLeft.app`을 `/Applications`로 옮겨 실행합니다. Claude Code, Codex, Grok은 각 CLI가 설치되고 로그인되어 있으면 저절로 나옵니다. [docs/ko/mac-app.md](docs/ko/mac-app.md)를 참고하세요.

**Mac 앱을 직접 빌드**하려면 Xcode가 필요하고(Xcode 27.1에서 개발), Apple 개발자 계정은 없어도 됩니다. 결과물은 `mac/PaceLeftCollector/build/PaceLeft.app`입니다.

```bash
mac/PaceLeftCollector/scripts/build-app.sh
```

**[TestFlight에서 iPhone 앱 받기](https://testflight.apple.com/join/N1jfQb4p)** (iOS 17 이상, 무료 베타)

Apple의 TestFlight 앱을 설치한 뒤 iPhone에서 링크를 엽니다. Mac에서 계정의 **iPhone으로 보내기**를 켜고, iPhone 앱 설정의 *Mac*에서 같은 계정을 켭니다. 두 기기에 같은 Apple 계정으로 로그인되어 있어야 합니다. [docs/ko/mac-app.md](docs/ko/mac-app.md#iphone으로-보내기)를 참고하세요. 아직 App Store에는 없습니다.

iPhone 앱을 직접 빌드하려면 [docs/ko/build.md](docs/ko/build.md)를 참고하세요. 내려받은 Mac 앱은 직접 빌드한 iPhone 앱으로 값을 보낼 수 없으니 두 앱을 모두 빌드하세요.

## 개인정보

사용량은 내 기기에 저장되고, 보내기를 켜면 내 iCloud에도 저장됩니다. 개발자에게 보내는 것은 없습니다. PaceLeft 서버, 분석 도구, 오류 수집이 없습니다. [docs/ko/privacy.md](docs/ko/privacy.md)를 참고하세요.

## 기여

버그 신고와 풀 리퀘스트는 한국어와 영어 모두 환영합니다. [CONTRIBUTING.md](CONTRIBUTING.md)부터 읽어 주세요. 보안 문제는 [SECURITY.md](SECURITY.md)에 적힌 방법으로 알려 주세요.

## 라이선스와 상표

[MIT](LICENSE). PaceLeft는 독립 프로젝트이며 Anthropic, OpenAI, xAI, Apple과 제휴하거나 이들의 승인, 후원을 받지 않았습니다. Claude, Claude Code, Codex, ChatGPT, Grok, iPhone, Mac, iCloud는 각 소유자의 상표이며, PaceLeft가 무엇과 함께 동작하는지 설명하는 데만 썼습니다.
