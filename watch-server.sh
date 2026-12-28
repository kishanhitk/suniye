#!/bin/bash
# watch-server.sh: every 3 seconds, what the model server of Suniye does (its slot, the reply so far, CPU, memory, state) into
# out/server/slots.jsonl, and after 100 seconds of one request the stacks of its threads. Beside it the processes that use the
# most CPU at this time, and the stacks of one that takes much of it from the model. Only for a GitHub machine.
set -u
[ "${GITHUB_ACTIONS:-}" = true ] || { echo "only for a GitHub machine" >&2; exit 1; }
out=$PWD/out/server; mkdir -p "$out"
while true; do
  top -l 2 -s 2 -n 9 -o cpu -stats pid,command,cpu > "$out/top.txt"
  p=$(pgrep -x llama-server | head -1); [ -n "$p" ] || continue
  arguments=$(ps -ww -o args= -p "$p") || continue
  port=$(sed -E 's/.*--port ([0-9]+).*/\1/' <<< "$arguments"); key=$(sed -E 's/.*--api-key ([^ ]+).*/\1/' <<< "$arguments")
  curl -s -m 4 -H "Authorization: Bearer $key" "http://127.0.0.1:$port/slots" > "$out/slots.json"; code=$?
  python3 -I - "$out" "$p" "$code" "$(ps -o pcpu=,rss=,state=,time= -p "$p")" "$(sysctl -n vm.swapusage)" <<'E'
import json, re, subprocess, sys, time
from pathlib import Path
out, pid, code, ps, swap = Path(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4].split(), sys.argv[5]
state = out / "state.json"
lines = (out / "top.txt").read_text().split("PID ")[-1].splitlines()[1:]
used = [(int(m[1]), m[2], float(m[3])) for m in (re.match(r"\s*(\d+)\S*\s+(.*?)\s+([\d.]+)\S*\s*$", l) for l in lines) if m]
old = json.loads(state.read_text()) if state.exists() else {}
row = {"at": time.strftime("%H:%M:%S"), "pid": pid, "ps": ps, "swap": swap, "top": [f"{name} {cpu:.0f}" for _, name, cpu in used]}
try:
    slot = json.loads((out / "slots.json").read_text())[0]
    text = slot.get("generated") or ""
    row |= {"task": slot.get("id_task"), "busy": slot.get("is_processing"), "next": slot.get("next_token"), "characters": len(text), "text": text[-160:]}
except Exception as error:
    row |= {"error": f"curl {code} {error!r}", "task": old.get("task"), "busy": True}
same = old.get("task") == row.get("task") and old.get("pid") == pid
began = old.get("began", time.time()) if same else time.time()
row["s"] = round(time.time() - began, 1)
sampled = old.get("sampled", 0) if same else 0
if row.get("busy"):
    with open(out / "slots.jsonl", "a") as file:
        file.write(json.dumps(row, ensure_ascii=False) + "\n")
    if row["s"] > 100 and sampled < 2 and row["s"] > 100 + 40 * sampled:
        sampled += 1
        subprocess.run(["sudo", "sample", pid, "3", "-file", str(out / f"stacks-task-{row.get('task')}-{sampled}.txt")], capture_output=True)
seen = old.get("others", {})
for other, name, cpu in used:
    if row.get("busy") and name != "llama-server" and cpu > 40 and seen.get(name, 0) < 3:
        seen[name] = seen.get(name, 0) + 1
        subprocess.run(["sudo", "sample", str(other), "2", "-file", str(out / f"stacks-{name.replace(' ', '-').replace('/', '-')}-{seen[name]}.txt")], capture_output=True)
        break
state.write_text(json.dumps({"task": row.get("task"), "pid": pid, "began": began, "sampled": sampled, "others": seen}))
E
done
