#!/bin/zsh
# iCloud 서명 동기화용 Developer ID 프로파일(Config/FAKUKUMail.provisionprofile)을 Xcode 자동 서명으로 만든다.
# 처음 한 번, 또는 프로파일이 틀어졌을 때 (docs/ICLOUD.md). Xcode에 개발자 계정(팀 8S2Y83DCGM)이 로그인돼 있어야 한다.
#  - 개발자 계정에 iCloud 컨테이너(iCloud.com.fakukulab.fakukumail)와 앱 ID의 iCloud가 없으면 만든다 (컨테이너는 만들면 지울 수 없다).
#  - tools/signing-helper의 껍데기 앱을 보관(archive) → Developer ID로 내보내(export) 그 안의 프로파일을 꺼내 온다.
# 껍데기 앱은 배포하지 않는다. 마지막에 그 앱으로 iCloud 컨테이너에 파일을 쓰고 읽고 지워 권한이 되는지 확인한다.
set -euo pipefail
here=${0:A:h:h}
work="$HOME/Library/Developer/FAKUKUMail/signing-helper"
rm -rf "$work"; mkdir -p "$work"
cp -R "$here/tools/signing-helper/." "$work/"
cd "$work"
xcodegen generate >/dev/null
xcodebuild -project FAKUKUSigning.xcodeproj -scheme FAKUKUSigning -configuration Release -destination 'generic/platform=macOS' \
  -archivePath build/FAKUKUSigning.xcarchive -allowProvisioningUpdates archive | tail -1
xcodebuild -exportArchive -archivePath build/FAKUKUSigning.xcarchive -exportPath build/export \
  -exportOptionsPlist ExportOptions.plist -allowProvisioningUpdates | tail -1
profile="build/export/FAKUKUSigning.app/Contents/embedded.provisionprofile"
[[ -f "$profile" ]] || { echo "프로파일을 받지 못했습니다" >&2; exit 1; }
cp "$profile" "$here/Config/FAKUKUMail.provisionprofile"
python3 "$here/tools/check_profile.py" "$here/Config/FAKUKUMail.provisionprofile"
echo "프로파일 확인 통과: Config/FAKUKUMail.provisionprofile"
echo "--- iCloud 컨테이너 접근 확인 (껍데기 앱)"
./build/export/FAKUKUSigning.app/Contents/MacOS/FAKUKUSigning
