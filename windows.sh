#!/bin/bash
# windows.sh <version or Suniye.app> <name> <list|pages>:<count of meetings>...
# Installs the app on a GitHub machine and measures its windows with many meetings.
set -u
[ "${GITHUB_ACTIONS:-}" = true ] || { echo "only for a GitHub machine" >&2; exit 1; }
cd "$(dirname "$0")" || exit 1
app=$1 name=$2; shift 2
echo "$(sw_vers -productVersion), $(sysctl -n machdep.cpu.brand_string), $(sysctl -n hw.ncpu) cores, $(sysctl -n hw.memsize | awk '{print $1 / 1073741824}') GB"
# No event of this test may reach the analytics.
echo "0.0.0.0 ingest.suniye.kishans.in" | sudo tee -a /etc/hosts > /dev/null
sudo dscacheutil -flushcache; sudo killall -HUP mDNSResponder; sleep 1
if curl -s -m 5 -o /dev/null https://ingest.suniye.kishans.in/; then echo "the analytics host still answers"; exit 1; fi
case $app in
  *.app) ditto "$app" /Applications/Suniye.app ;;
  *)
    curl -sSL -o Suniye.dmg "https://github.com/kishanhitk/suniye/releases/download/v$app/Suniye.dmg" || exit 1
    hdiutil attach -nobrowse -readonly -mountpoint "$PWD/dmg" Suniye.dmg > /dev/null && ditto dmg/Suniye.app /Applications/Suniye.app || exit 1
    hdiutil detach dmg > /dev/null ;;
esac
for test in "$@"; do
  echo "=== $name, $test"
  case $test in
    list:*) ./listsearch/run.sh "$name" "${test#*:}" 60 ;;
    pages:*) ./pages/run.sh "$name" "${test#*:}" ;;
  esac
  screencapture -x "screen-$name-${test/:/-}.png"
done
mkdir -p out && cp -R listsearch/out out/list; [ -d pages/out ] && cp -R pages/out out/pages; mv screen-*.png out/
cp "$HOME/Library/Application Support/Suniye/logs/app.log" out/ 2> /dev/null; true
