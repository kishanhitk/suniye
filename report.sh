#!/bin/bash
# report.sh <name>: every 20 seconds, the last lines of the log and the state of the machine, in a check of this commit.
# They stay when GitHub loses the machine, which leaves no log.
set -u
id=$(gh api "repos/$GITHUB_REPOSITORY/check-runs" -f name="log of $1" -f head_sha="$GITHUB_SHA" -f status=in_progress --jq .id) || { echo "report: no check"; exit 1; }
while true; do
  {
    echo '```'
    date -u; uptime; df -k / | tail -1; sysctl -n vm.swapusage
    vm_stat | sed -n '2,7p' | tr -s ' ' | tr '\n' ' '; echo
    ps -Aceo pcpu,rss,etime,comm -r | head -12
    tail -n 45 out/log.txt | cut -c1-220 | sed 's/Developer ID Application: [^(]*/the developer /'
    echo '```'
  } > report.txt 2>&1
  gh api -X PATCH "repos/$GITHUB_REPOSITORY/check-runs/$id" -f status=in_progress -F 'output[title]=state' -F 'output[summary]=@report.txt' > /dev/null || echo "report: not sent at $(date +%H:%M:%S)"
  sleep 20
done
