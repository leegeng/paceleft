# 빌드

[English](../build.md)

macOS 14 이상과 Xcode가 필요합니다. Xcode 27.1에서 개발했고 이전 버전은 확인하지 않았습니다. 외부 라이브러리는 쓰지 않습니다.

## iCloud 없이 Mac 앱만

```bash
mac/PaceLeftCollector/scripts/build-app.sh
```

결과물인 `mac/PaceLeftCollector/build/PaceLeft.app`은 이 Mac에서만 쓰는 서명으로 만들어집니다. 다른 사람에게 주려면 Developer ID 서명과 공증이 필요하며, 이 저장소에는 설정되어 있지 않습니다.

## iCloud로 연결한 Mac과 iPhone 앱

유료 Apple Developer 멤버십이 필요하고, 두 기기의 iCloud에 같은 Apple 계정으로 로그인되어 있어야 합니다.

1. 예시 설정을 복사합니다. 복사한 파일은 git에 올라가지 않습니다.

   ```bash
   cp ios/Config/Local.xcconfig.example ios/Config/Local.xcconfig
   ```

2. `ios/Config/Local.xcconfig`를 고칩니다.
   - 내 Team ID
   - 내가 정한 번들 id, App Group, iCloud 컨테이너 이름
   - 끝의 네 줄에서 `//`를 지웁니다. 네 줄은 함께 설정하세요. 컨테이너 이름만 있고 권한이 없으면 iCloud를 열 때 앱이 종료될 수 있습니다.

3. `mac/PaceLeftMac.xcodeproj`를 열어 `PaceLeft` 스킴을 실행합니다. 그다음 `ios/PaceLeft.xcodeproj`를 열어 iPhone에서 `PaceLeft` 스킴을 실행합니다. Xcode가 번들 id, App Group, iCloud 컨테이너를 내 팀에 등록합니다. **iCloud 컨테이너는 한 번 만들면 지울 수 없습니다.**

4. Mac 앱을 `/Applications`에 두고 계정의 **iPhone으로 보내기**를 켠 뒤, iPhone 앱 설정에서 그 계정을 켭니다.

새 컨테이너가 동작하기까지 10분쯤 걸릴 수 있고, 그동안 iCloud 오류가 보일 수 있습니다.

개발 빌드는 CloudKit 개발 환경을, 배포 빌드는 운영 환경을 씁니다. Mac과 iPhone이 같은 환경이어야 합니다. 배포하기 전에 CloudKit 콘솔에서 스키마를 운영 환경에 배포하세요.

## iCloud 없이 iPhone 앱만

빌드와 실행은 되지만 표시할 값이 없습니다. 화면을 보려면 Debug 빌드를 실행 인자 `-PaceLeftMock`으로 실행하세요. 샘플 데이터가 나옵니다.
