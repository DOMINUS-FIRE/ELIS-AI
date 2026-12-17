#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bash tools/prepare-mac.sh
xcodebuild -project ELISMobile.xcodeproj -scheme ELISMobile \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath "$PWD/build/DerivedData" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  build
APP="build/DerivedData/Build/Products/Release-iphoneos/ELIS.app"
test -f "$APP/ELIS"
rm -rf build/ipa
mkdir -p build/ipa/Payload
ditto "$APP" build/ipa/Payload/ELIS.app
rm -f build/ELIS-Mobile-v0.1.1-unsigned.ipa
(cd build/ipa && ditto -c -k --sequesterRsrc --keepParent Payload ../ELIS-Mobile-v0.1.1-unsigned.ipa)
echo "Unsigned IPA: build/ELIS-Mobile-v0.1.1-unsigned.ipa"
