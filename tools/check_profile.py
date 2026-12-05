#!/usr/bin/env python3
"""Developer ID 프로비저닝 프로파일이 iCloud 서명 동기화에 쓸 수 있는지 확인한다.
사용: tools/check_profile.py Config/FAKUKUMail.provisionprofile   (맞으면 0, 아니면 이유를 적고 1)
프로파일이 틀린 채 서명하면 앱이 켜지지 않으므로, build.sh와 tools/release.sh가 서명 전에 부른다."""
import datetime
import plistlib
import subprocess
import sys

TEAM = "8S2Y83DCGM"
APP_ID = f"{TEAM}.com.fakukulab.fakukumail"
CONTAINER = "iCloud.com.fakukulab.fakukumail"


def fail(message):
    print(f"프로파일 문제: {message}", file=sys.stderr)
    sys.exit(1)


path = sys.argv[1]
decoded = subprocess.run(["security", "cms", "-D", "-i", path], capture_output=True)
if decoded.returncode != 0:
    fail("프로파일을 읽지 못했습니다 (파일이 깨졌거나 프로비저닝 프로파일이 아닙니다)")
profile = plistlib.loads(decoded.stdout)
entitlements = profile.get("Entitlements", {})

expires = profile.get("ExpirationDate")
if expires and expires.replace(tzinfo=None) < datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None):
    fail(f"만료됐습니다 ({expires:%Y-%m-%d}). developer.apple.com에서 다시 받으세요")
if entitlements.get("com.apple.application-identifier") != APP_ID:
    fail(f"앱 ID가 {APP_ID}가 아닙니다: {entitlements.get('com.apple.application-identifier')}")
if CONTAINER not in (entitlements.get("com.apple.developer.icloud-container-identifiers") or []):
    fail(f"iCloud 컨테이너 {CONTAINER}가 들어 있지 않습니다")
if CONTAINER not in (entitlements.get("com.apple.developer.ubiquity-container-identifiers") or []):
    fail(f"문서 보관함 컨테이너 {CONTAINER}가 들어 있지 않습니다")
services = entitlements.get("com.apple.developer.icloud-services") or []
if "CloudDocuments" not in services and "*" not in services:
    fail(f"iCloud 문서(CloudDocuments) 서비스가 없습니다: {services}")
if profile.get("ProvisionedDevices"):
    fail("개발용 프로파일입니다 (기기 목록이 있습니다). 배포용 Developer ID 프로파일이 필요합니다")
sys.exit(0)
