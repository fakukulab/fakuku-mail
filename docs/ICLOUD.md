# iCloud 서명 동기화

저장한 서명과 기본 서명 규칙을 iCloud로 맥·아이폰·아이패드에 맞춘다 (S-097). 같은 Apple 계정이면 된다. 메일 서버나 개발자 서버를 거치지 않는다.

## 동작

- iCloud 문서 보관함 `iCloud.com.fakukulab.fakukumail`의 `Documents/signatures.json` 한 파일 (`SignatureCloudSync`).
- 이 기기의 서명과 iCloud의 것을 합쳐(`SignatureSync.merge`) 양쪽에 같은 결과를 쓴다. 어느 쪽 내용도 잃지 않는다.
  - 서명: 같은 서명을 양쪽에서 고쳤으면 나중에 고친 것. 한쪽에만 있으면 둘 다 남는다 (새로 만든 서명).
  - 지움: 지운 서명의 기록(90일)을 남겨 다른 기기에서도 지운다. 지운 뒤에 다른 기기에서 고쳤으면 살아난다.
  - 기본 서명 규칙: 나중에 고친 쪽 (`rulesUpdatedAt`).
  - 차례: iCloud 파일의 차례를 따른다 (기기끼리 서로 고치는 일이 되풀이되지 않게).
- 맞추는 때: 고친 뒤 1.5초, 다른 기기가 고쳐 파일이 바뀌었을 때(NSMetadataQuery), 앱을 앞으로 가져올 때, 설정 > 서명 > "지금 동기화".
- iCloud가 같은 파일의 동시 수정을 충돌로 알리면(NSFileVersion) 그 판들도 모두 합친다.
- 설정 > 서명 > "iCloud로 다른 기기와 동기화" (기본 켬). iCloud에 로그인하지 않았거나 이 빌드에 iCloud 권한이 없으면 아무것도 하지 않고 "iCloud를 쓸 수 없습니다"로 보인다.
- 테스트·스냅숏·데모는 iCloud를 건드리지 않는다. 셀프 테스트는 두 기기를 한 폴더로 흉내 낸다.

## 빌드·배포에 필요한 것 (Developer ID + iCloud)

iCloud 권한은 프로비저닝 프로파일과 함께여야 한다. 프로파일 없이 iCloud 권한으로 서명하면 앱이 켜지지 않는다.

1. **개발자 계정**(팀 8S2Y83DCGM)에 iCloud 컨테이너 `iCloud.com.fakukulab.fakukumail`을 만들고, 앱 ID `com.fakukulab.fakukumail`(맥)과 `com.fakukulab.fakukumail.ios`(iOS)에 iCloud(문서)를 켠다.
2. 맥용 **Developer ID 프로파일**을 받아 `Config/FAKUKUMail.provisionprofile`로 둔다.
3. `tools/check_profile.py Config/FAKUKUMail.provisionprofile`가 아무 말 없이 끝나면 맞다.
4. 그 뒤 `./build.sh`와 `tools/release.sh`가 자동으로 프로파일을 앱에 넣고 `Config/FAKUKUMail-iCloud.entitlements`로 서명한다 (`tools/icloud_signing.sh`).
   - 프로파일 파일이 없으면 예전처럼 iCloud 없이 서명한다. 서명 동기화만 꺼진 채로 나간다.
   - 프로파일이 있는데 틀리면(만료, 앱 ID·컨테이너 불일치) 개발 빌드는 경고하고 iCloud 없이, 배포는 멈춘다.
5. 프로파일은 만료되면 다시 받아야 한다 (`check_profile.py`가 만료도 확인한다).

## 확인

```
codesign -d --entitlements - "$HOME/Applications/FAKUKU Mail.app" | grep icloud   # 권한이 들어갔는지
ls ~/Library/Mobile\ Documents/iCloud~com~fakukulab~fakukumail/Documents/            # signatures.json
```

두 기기에서: 한쪽에서 서명을 만들거나 고치면 몇 초~1분 안에 다른 쪽 설정 > 서명에 나타난다.
