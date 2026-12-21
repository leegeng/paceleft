# Mac 앱

[English](../mac-app.md)

PaceLeft는 Dock 아이콘 없이 메뉴 막대에만 있습니다. 메뉴 막대의 숫자는 현재 한도 중 가장 적게 남은 비율입니다.

## 처음 실행할 때

1. `PaceLeft.app`을 `/Applications`처럼 계속 둘 위치에 놓고 실행합니다. Claude Code가 앱 안의 도우미를 실행하므로, 나중에 앱을 옮기면 다시 설치할 때까지 상태 표시줄이 동작하지 않습니다.
2. **Claude Code, Codex, Grok**은 `claude`(2.1.353 이상), `codex`, `grok`이 설치되고 로그인되어 있으면 저절로 나옵니다.
3. 선택 사항: 터미널에서 Claude Code를 쓰는 동안 5분을 기다리지 않고 값을 갱신하려면 *Claude Code 상태 표시줄* 옆의 **관리…** 를 열고 **설치…** 를 누르세요. 바꾸기 전에 바뀔 내용을 그대로 보여 줍니다.

## Claude Code 상태 표시줄

`~/.claude/settings.json`(또는 `$CLAUDE_CONFIG_DIR` 안의 파일)에서 `statusLine`만 바꿉니다. 파일을 다시 쓰므로 키 순서와 들여쓰기는 바뀔 수 있고, 먼저 백업합니다.

- 원래 쓰던 상태 표시줄은 같은 입력으로 계속 실행되고 출력도 그대로 보입니다. 없었다면 `PaceLeft · 5h 24% used · wk 41% used` 같은 짧은 줄을 보여 줍니다.
- **이전으로 되돌리기…** 는 원래 상태 표시줄로 되돌립니다. PaceLeft를 설치한 뒤 다른 것으로 바뀌었다면 건드리지 않습니다.
- 다른 도구가 상태 표시줄을 바꾸면 패널에 알려 줍니다. 다시 설치해 둘 다 실행하거나, 다른 도구의 것을 그대로 둘 수 있습니다.

## 계정

CLI가 알려 주는 계정과 조직으로 구분해 계정마다 카드를 만듭니다. 확인할 수 없으면 짐작하지 않고 계정 이름 없이 표시합니다. 하루 동안 새 값이 없는 계정은 ×로 목록에서 뺄 수 있고 기록은 남습니다.

## iPhone으로 보내기

카드마다 **iPhone으로 보내기** 스위치가 있고 처음에는 꺼져 있습니다. iCloud를 설정한 빌드에서만 보입니다([build.md](build.md)). 끄면 그 계정의 값을 iCloud에서 지웁니다. **iCloud에서 지우기…** 는 이 Mac이 보낸 것을 모두 지웁니다.

iPhone에서는 설정을 열고 *Mac* 아래에서 원하는 계정을 켭니다. 표시되는 시각은 받은 때가 아니라 Mac이 값을 읽은 때입니다.

## 명령줄

도우미는 따로 쓸 수도 있습니다.

```bash
/Applications/PaceLeft.app/Contents/MacOS/paceleft-collector help
```

| 명령 | 하는 일 |
|---|---|
| `claude` | `/usage`로 Claude Code 한도 읽기 |
| `codex [--watch]` | Codex 한도를 한 번 읽거나, 갱신될 때마다 계속 읽기 |
| `grok` | Grok 주간 한도 읽기 |
| `show` | 저장된 최신 값 출력 |
| `claude-install [--yes]` | 상태 표시줄 설치. `--yes`가 없으면 무엇이 바뀌는지만 표시 |
| `claude-uninstall [--yes]` | 이전 상태 표시줄로 되돌리기 |

## PaceLeft 지우기

1. 상태 표시줄의 **관리…** 에서 **이전으로 되돌리기…** 를 누릅니다.
2. iPhone으로 보낸 적이 있으면 **iCloud에서 지우기…** 를 누릅니다.
3. 앱을 종료하고 지웁니다.
4. 기록과 백업까지 지우려면 `~/Library/Application Support/PaceLeft`를 삭제합니다.
