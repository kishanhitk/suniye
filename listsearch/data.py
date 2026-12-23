"""Usage: data.py <home> <count>. Finished meetings of 35 minutes each, three a day, with a transcript of about 5,250 words from the public and own eval sets."""
import json
import os
import shutil
import sys
import uuid
from datetime import datetime, timedelta, timezone
from pathlib import Path

E = Path(__file__).resolve().parent.parent
RATE = 16_000
root = Path(sys.argv[1]) / "Library/Application Support/Suniye/meetings"
assert os.environ.get("GITHUB_ACTIONS") == "true", "only for a GitHub machine"
pool = [s["text"] for p in sorted((E / "set/meetings-conversations").glob("*.json")) for s in json.loads(p.read_text())["segments"]]
for old in root.glob("*-5a11-*"):
    shutil.rmtree(old)
stamp = lambda t: t.strftime("%Y-%m-%dT%H:%M:%S.000Z")
now, at = datetime.now(timezone.utc).replace(minute=0, second=0, microsecond=0), 0
for n in range(int(sys.argv[2])):
    key = f"{uuid.uuid5(uuid.NAMESPACE_URL, f'suniye-list-{n}')}"
    key = key[:14] + "5a11" + key[18:]
    folder = root / key
    folder.mkdir(parents=True)
    began = now - timedelta(days=1 + n // 3, hours=n % 3)
    rows, words, t = [], 0, 0
    while words < 35 * 150:
        text = pool[at % len(pool)]
        at += 1
        length = max(1, len(text.split()) * 60 // 150)
        rows.append({"audioStart": t * RATE, "audioEnd": (t + length) * RATE, "id": str(uuid.uuid5(uuid.NAMESPACE_URL, f"{key}-{len(rows)}")).upper(), "text": text, "track": "you" if len(rows) % 2 else "them"})
        t, words = t + length, words + len(text.split())
    record = {
        "audioStart": 0, "callPlayedOnSpeakers": False, "endedAt": stamp(began + timedelta(seconds=t)), "id": key.upper(), "microphoneSilences": [], "namedSpeakers": False, "pauses": [], "recordingStart": 0,
        "startedAt": stamp(began), "status": "done", "summaryEngine": "local_model", "summaryOnThisMac": False, "templateID": "automatic", "title": f"{'Budget round' if n % 7 == 0 else 'Weekly sync'} {n + 1}",
        "titleSource": "user", "tracks": ["you", "them"], "transcriptWrittenAt": stamp(began + timedelta(seconds=t + 60)),
    }
    (folder / "meeting.json").write_text(json.dumps(record))
    (folder / "segments.jsonl").write_text("".join(json.dumps(r, sort_keys=True, separators=(",", ":"), ensure_ascii=False) + "\n" for r in rows))
    (folder / "summary.md").write_text("## Overview\nThe team went through the open work.\n\n## Decisions\n" + "".join(f"- {r['text'][:90]}\n" for r in rows[3:12]) + "\n## Action items\n- [ ] Send the notes\n")
print(f"{sys.argv[2]} meetings, {sum(p.stat().st_size for p in root.rglob('*') if p.is_file()) // 1_000_000} MB")
