# 빌드

[English](../build.md)

macOS 14 이상과 Xcode가 필요합니다. Xcode 27.1에서 개발했고 이전 버전은 확인하지 않았습니다. 외부 라이브러리는 쓰지 않습니다.

## iCloud 없이 Mac 앱만

```bash
mac/PaceLeftCollector/scripts/build-app.sh
```

결과물인 `mac/PaceLeftCollector/build/PaceLeft.app`은 이 Mac에서만 쓰는 서명으로 만들어집니다. 다른 사람에게 줄 앱을 만들려면 [배포용 다운로드 만들기](#배포용-다운로드-만들기)를 보세요.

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

Xcode에서 실행한 빌드는 CloudKit 개발 환경을, 배포 빌드는 운영 환경을 씁니다. 두 환경은 데이터를 공유하지 않으므로 Mac과 iPhone이 같은 환경이어야 합니다.

## iCloud 없이 iPhone 앱만

빌드와 실행은 되지만 표시할 내 값이 없습니다. 화면을 보려면 빈 화면에서 **샘플 보기**를 누르세요.

## 배포용 다운로드 만들기

`release-app.sh`는 macOS 14 이상의 어느 Mac에서나 열리는 `PaceLeft.zip`을 만듭니다. 앱과 그 안의 도우미를 Developer ID로 서명하고, iCloud를 운영 환경으로 바꾸고, Apple 공증을 받은 뒤 결과를 검사합니다. 어디에도 게시하지 않습니다.

**첫 배포 전에 한 번**

1. 위의 iCloud 설정을 마칩니다.
2. Developer ID Application 인증서를 만듭니다. 팀의 계정 소유자(Account Holder)만 만들 수 있습니다. Xcode의 Settings → Apple Accounts에서 팀을 고르고 Manage Certificates → **+** → Developer ID Application을 선택합니다. 인증서는 개인 키와 함께 백업해 두세요. 앱을 내려받은 사람은 서명에서 팀 이름과 Team ID를 볼 수 있습니다.
3. 공증 서비스에 쓸 로그인 정보를 키체인에 저장합니다. 명령이 Apple 계정, [앱 암호](https://support.apple.com/ko-kr/102654), Team ID를 묻습니다.

   ```bash
   xcrun notarytool store-credentials paceleft-notary
   ```

4. CloudKit 스키마를 배포합니다. 운영 환경은 레코드 유형을 자동으로 만들지 않으므로, 이 단계를 빠뜨리면 iPhone으로 보내기가 실패합니다.
   - Xcode에서 실행한 빌드로 계정 하나를 iPhone으로 보내 개발 스키마를 만듭니다.
   - [CloudKit 콘솔](https://icloud.developer.apple.com)에서 컨테이너를 고르고, 개발 스키마에 `UsageObservation` 레코드 유형과 암호화된 `payload` 필드가 있는지 확인합니다.
   - **Deploy Schema Changes…** 를 눌러 운영 환경에 배포합니다. **운영 환경에 배포한 레코드 유형과 필드는 나중에 지울 수 없습니다.**

**배포할 때마다**

1. `mac/Config/PaceLeftMac.xcconfig`의 `MARKETING_VERSION`과 `CURRENT_PROJECT_VERSION`을 올리고 커밋합니다.
2. 빠진 것이 있는지 확인합니다.

   ```bash
   mac/PaceLeftCollector/scripts/release-app.sh --check
   ```

3. 다운로드 파일을 만듭니다. 처음에는 `--allow-provisioning-updates`를 붙여 Xcode가 Developer ID 프로비저닝 프로파일을 만들게 합니다.

   ```bash
   mac/PaceLeftCollector/scripts/release-app.sh
   ```

4. `mac/PaceLeftCollector/build/release/PaceLeft.zip`의 앱을 열어 써 봅니다. 되도록 다른 Mac에서 확인하세요.

Developer ID 인증서 없이 빌드만 시험하려면 `--rehearse`를 씁니다. 개발용 인증서로 서명하고 아무것도 올리지 않습니다. 이 빌드의 프로파일에는 내 기기 목록이 들어 있으니 다른 사람에게 주지 마세요.

**iPhone 앱도 운영 환경을 써야 합니다.** 내려받은 Mac 앱은 Xcode에서 실행한 iPhone 앱과 연결되지 않습니다. 같은 iCloud 컨테이너로 만든 TestFlight나 App Store 빌드를 쓰세요. 전에 보낸 값은 개발 환경에 남고, Mac이 새 값을 보냅니다.

## iPhone 앱을 TestFlight에 올리기

`testflight.sh`는 iPhone 앱과 위젯을 CloudKit 운영 환경용으로 빌드하고 검사한 뒤 App Store Connect에 올립니다. 그곳에서 빌드를 테스트 그룹에 넣기 전까지는 테스터에게 아무것도 가지 않습니다.

**처음 올리기 전에 한 번**

1. 위의 iCloud 설정을 마치고 CloudKit 스키마를 운영 환경에 배포합니다.
2. [App Store Connect](https://appstoreconnect.apple.com)에서 앱 → **+** → **신규 앱**을 고릅니다. iOS, 이름, 기본 언어, 내 `PACELEFT_BUNDLE_ID`, 원하는 SKU를 넣습니다. 앱 이름은 App Store 전체에서 겹칠 수 없습니다.
3. Xcode에 같은 팀으로 로그인되어 있는지 확인합니다. 처음 올릴 때 Xcode가 배포 인증서와 App Store 프로파일을 만듭니다.

**빌드를 올릴 때마다**

1. 새 버전이라면 `ios/Config/Common.xcconfig`의 `MARKETING_VERSION`을 올리고 커밋합니다. 빌드 번호는 업로드할 때 Xcode가 올립니다.
2. 올리지 않고 빌드와 검사만 합니다. 개발용 인증서를 씁니다.

   ```bash
   ios/scripts/testflight.sh --rehearse
   ```

3. 올립니다.

   ```bash
   ios/scripts/testflight.sh --upload
   ```

4. Apple의 처리가 끝나면 TestFlight 탭을 엽니다. 내부 테스터(App Store Connect 팀 구성원) 그룹에 빌드를 넣으면 바로 설치할 수 있습니다. 외부 테스터와 공개 링크는 먼저 Apple의 간단한 심사를 받아야 합니다. 빌드는 90일 동안 쓸 수 있습니다.

Mac도 운영 환경을 써야 합니다. 같은 컨테이너로 `release-app.sh`가 만든 Mac 앱을 설치하세요. Xcode에서 실행한 Mac 앱은 TestFlight 빌드와 연결되지 않습니다. TestFlight 앱은 같은 iPhone에 Xcode로 설치한 앱을 대신합니다.
