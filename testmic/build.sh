#!/bin/bash
# build.sh <voice.f32>: builds the test microphone from BlackHole (GPL-3.0) at a fixed commit, puts the voice into it,
# installs it and restarts the audio service. It compiles once; a new voice only replaces the file, and the voice that is
# installed already changes nothing. Only for a GitHub machine.
set -eu
[ "${GITHUB_ACTIONS:-}" = true ] || { echo "only for a GitHub machine" >&2; exit 1; }
HERE=$(cd "$(dirname "$0")" && pwd)
WORK=$RUNNER_TEMP/testmic
COMMIT=fd80bb03a7e64de91f95698acff67168d28ab195
if ! grep -q TestMic_Read "$WORK/src/BlackHole/BlackHole.c" 2>/dev/null; then
  rm -rf "$WORK/src"
  git clone -q https://github.com/ExistentialAudio/BlackHole.git "$WORK/src"
  git -C "$WORK/src" checkout -q "$COMMIT"
  python3 -I "$HERE/patch.py" "$WORK/src/BlackHole/BlackHole.c"
fi
BUNDLE=$WORK/TestMic.driver
if [ ! -f "$BUNDLE/Contents/MacOS/TestMic" ]; then
  mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"
  clang -bundle -O2 -o "$BUNDLE/Contents/MacOS/TestMic" \
    -DkDriver_Name='"TestMic"' -DkPlugIn_BundleID='"dev.check.testmic"' -DkHas_Driver_Name_Format=false \
    -DkDevice_Name='"Test Voice"' -DkDevice2_Name='"Test Headphones"' -DkDevice2_IsHidden=false \
    -DkDevice_HasOutput=false -DkDevice2_HasInput=false -DkManufacturer_Name='"Test"' -DkSampleRates=48000 \
    -framework CoreAudio -framework CoreFoundation -framework Accelerate "$WORK/src/BlackHole/BlackHole.c" 2> "$WORK/clang.log" \
    || { cat "$WORK/clang.log"; exit 1; }
  cp "$HERE/Info.plist" "$BUNDLE/Contents/Info.plist"
fi
INSTALLED=/Library/Audio/Plug-Ins/HAL/TestMic.driver/Contents/Resources/voice.f32
if cmp -s "$1" "$INSTALLED"; then
  echo "build.sh: this voice is installed already"
  exit 0
fi
cp -c "$1" "$BUNDLE/Contents/Resources/voice.f32"
codesign --force --sign - "$BUNDLE"
sudo rm -rf /Library/Audio/Plug-Ins/HAL/TestMic.driver
sudo cp -cR "$BUNDLE" /Library/Audio/Plug-Ins/HAL/
sudo killall coreaudiod || true
for _ in $(seq 40); do SwitchAudioSource -a -t input 2>/dev/null | grep -qx "Test Voice" && break; sleep 0.5; done
SwitchAudioSource -a -t input | grep -qx "Test Voice" || { echo "build.sh: no Test Voice device"; SwitchAudioSource -a; exit 1; }
echo "build.sh: Test Voice has $(($(stat -f %z "$1") / 4)) frames"
