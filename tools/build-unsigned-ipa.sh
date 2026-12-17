#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "${1:-}" != "--prepared" ]]; then
  bash tools/prepare-mac.sh
fi
xcodebuild -project ELISMobile.xcodeproj -scheme ELISMobile \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath "$PWD/build/DerivedData" \
  -clonedSourcePackagesDirPath "$PWD/build/SourcePackages" -skipPackageUpdates \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  build
APP="build/DerivedData/Build/Products/Release-iphoneos/ELIS.app"
test -f "$APP/ELIS"
# Package model data (not in the source repository); the neural voice is offline after install.
VOICE="vits-piper-ru_RU-irina-medium"
VOICE_TEMP="$(mktemp -d)"
trap 'rm -rf "$VOICE_TEMP"' EXIT
curl -fL --connect-timeout 20 --max-time 180 --retry 3 --retry-max-time 360 "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/$VOICE.tar.bz2" -o "$VOICE_TEMP/voice.tar.bz2"
tar -xjf "$VOICE_TEMP/voice.tar.bz2" -C "$VOICE_TEMP"
SOURCE="$VOICE_TEMP/$VOICE"
test -f "$SOURCE/ru_RU-irina-medium.onnx"
test -f "$SOURCE/tokens.txt"
test -d "$SOURCE/espeak-ng-data"
mkdir -p "$APP/ELISVoice"
cp "$SOURCE/ru_RU-irina-medium.onnx" "$SOURCE/tokens.txt" "$APP/ELISVoice/"
ditto "$SOURCE/espeak-ng-data" "$APP/ELISVoice/espeak-ng-data"
if [[ -f "$SOURCE/MODEL_CARD" ]]; then cp "$SOURCE/MODEL_CARD" "$APP/ELISVoice/"; fi
printf '%s
' 'Piper Irina model: https://huggingface.co/rhasspy/piper-voices/tree/main/ru/ru_RU/irina/medium' 'Sherpa-ONNX 1.13.8 source: https://github.com/k2-fsa/sherpa-onnx/tree/v1.13.8' 'eSpeak NG source: https://github.com/espeak-ng/espeak-ng' > "$APP/ELISVoice/SOURCES.txt"
# Bundle the word-level RUAccent dictionary so speech correction is offline.
ACCENT_BASE="https://huggingface.co/ruaccent/accentuator/resolve/b78ae5ea1e62beaf138bed1865cd8c3b0b5ca855/dictionary"
mkdir -p "$VOICE_TEMP/accent"
for DICT in accents omographs yo_words yo_homographs; do
  curl -fL --connect-timeout 20 --max-time 180 --retry 3 --retry-max-time 360 "$ACCENT_BASE/$DICT.json.gz" -o "$VOICE_TEMP/accent/$DICT.json.gz"
done
python3 tools/make-russian-accent.py "$VOICE_TEMP/accent" "$APP/RussianAccent.sqlite"
printf '%s\n' 'RUAccent / accentuator, MIT license, https://huggingface.co/ruaccent/accentuator/tree/b78ae5ea1e62beaf138bed1865cd8c3b0b5ca855' > "$APP/RussianAccent-Sources.txt"
curl -fL --connect-timeout 20 --max-time 180 --retry 3 --retry-max-time 360 "https://raw.githubusercontent.com/Den4ikAI/ruaccent/main/LICENSE" -o "$APP/RussianAccent-LICENSE.txt"
python3 tools/make-alarm.py "$APP/ELISAlarm.wav"
python3 tools/make-alarm.py "$APP/ELISAlarmBright.wav" bright
rm -rf build/ipa
mkdir -p build/ipa/Payload
ditto "$APP" build/ipa/Payload/ELIS.app
rm -f build/ELIS-Mobile-v0.1.8-unsigned.ipa
(cd build/ipa && ditto -c -k --sequesterRsrc --keepParent Payload ../ELIS-Mobile-v0.1.8-unsigned.ipa)
echo "Unsigned IPA: build/ELIS-Mobile-v0.1.8-unsigned.ipa"
