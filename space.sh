#!/bin/bash
# What macOS says about the free disk space: as usual, with its service for purgeable files off, and with this service frozen.
[ "${GITHUB_ACTIONS:-}" = true ] || { echo "only for a GitHub machine" >&2; exit 1; }
say() { echo "$(date +%H:%M:%S)  $1: $(./space)"; }
sw_vers | tr '\n' ' '; uptime; csrutil status
df -k /System/Volumes/Data
say "as usual"
label=com.apple.cache_delete
sudo launchctl print system/$label | grep -E "state|pid|program|path" | head -8
pid=$(pgrep -x deleted | head -1); echo "deleted: ${pid:-does not run}"
if [ -n "$pid" ]; then
  sudo kill -STOP "$pid"; start=$(date +%s)
  ./space > frozen.txt 2>&1 & probe=$!
  while kill -0 $probe 2>/dev/null && [ $(($(date +%s) - start)) -lt 90 ]; do sleep 1; done
  if kill -0 $probe 2>/dev/null; then echo "frozen service: no answer in 90 s"; else echo "frozen service: answer after $(($(date +%s) - start)) s: $(cat frozen.txt)"; fi
  sudo kill -CONT "$pid"; wait $probe; echo "after it goes on: $(cat frozen.txt)"
fi
sudo launchctl bootout system/$label; echo "bootout exit $?"
sleep 2; echo "deleted: $(pgrep -x deleted | tr '\n' ' ')"
say "service off"
sleep 20; say "service off, 20 s later"
sudo launchctl bootstrap system /System/Library/LaunchDaemons/$label.plist; echo "bootstrap exit $?"
sleep 5; say "service on again"
