# build.sh와 tools/release.sh가 불러 쓴다 (source). iCloud 서명 동기화를 켠 빌드로 서명할 수 있는지 정한다.
# 결과: icloud_enabled (true/false), icloud_profile, icloud_entitlements
#
# - Config/FAKUKUMail.provisionprofile (Developer ID 프로파일)이 없으면: iCloud 없이 예전처럼 서명한다.
# - 있으면 유효한지 확인하고(tools/check_profile.py) 앱에 넣고 iCloud 권한으로 서명한다.
# - 있는데 틀리면: 개발 빌드는 경고하고 iCloud 없이, 배포(RELEASE_REQUIRES_ICLOUD=1)는 멈춘다.
#   (프로파일이 틀린 채 iCloud 권한으로 서명하면 앱이 켜지지 않는다.)
icloud_profile="$here/Config/FAKUKUMail.provisionprofile"
icloud_entitlements="$here/Config/FAKUKUMail-iCloud.entitlements"
icloud_enabled=false
if [[ -f "$icloud_profile" ]]; then
  if python3 "$here/tools/check_profile.py" "$icloud_profile"; then
    icloud_enabled=true
  elif [[ "${RELEASE_REQUIRES_ICLOUD:-0}" == 1 ]]; then
    echo "error: iCloud 프로파일이 맞지 않아 배포를 멈춥니다. docs/ICLOUD.md를 보세요." >&2
    exit 1
  else
    echo "warning: iCloud 프로파일이 맞지 않아 iCloud 없이 빌드합니다 (서명 동기화는 꺼짐)" >&2
  fi
fi
