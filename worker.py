"""worker.py <requests.jsonl> <shard> <shards>: asks a part of the requests on a GitHub machine -> replies-<shard>.jsonl ({key, reply, finish, seconds})

A request is {key, text, limit}. The server arguments and the request settings are those of the app (LocalGemmaDefaults).
The requests are in the order of their text, so that neighbors share a transcript and the server reads it once.
By default the server can only go on from a place in the last 516 tokens of a prompt. When the prompts differ earlier, for example in found lines after
the transcript, it reads all again: LAB_ARGS=--swa-full of run.sh lets it go on from every place (more memory, same answers)."""
import json
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

BASE = "http://127.0.0.1:18080"


def post(path, body):
    request = urllib.request.Request(BASE + path, json.dumps(body).encode(), {"Content-Type": "application/json"})
    return json.load(urllib.request.urlopen(request, timeout=1200))


def part(rows, shard, shards):
    """The rows of one shard: neighbors, and each shard about the same number of characters."""
    total, used, mine = sum(len(r["text"]) + 2000 for r in rows), 0, []
    for row in rows:
        if used * shards // total == shard:
            mine.append(row)
        used += len(row["text"]) + 2000
    return mine


def main():
    path, shard, shards = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
    rows = part(sorted(map(json.loads, Path(path).read_text().splitlines()), key=lambda r: r["text"]), shard, shards)
    log = open("server.log", "w")
    more = Path("server-args.txt").read_text().split() if Path("server-args.txt").exists() else []
    server = subprocess.Popen(["server/llama-server", "--model", "model/gemma.gguf", "--ctx-size", "16384", "--parallel", "1", "--reasoning", "off",
                               "--spec-type", "draft-mtp", "--spec-draft-model", "model/drafter.gguf", "--host", "127.0.0.1", "--port", "18080", *more], stdout=log, stderr=log)
    for _ in range(600):
        try:
            if json.load(urllib.request.urlopen(f"{BASE}/health", timeout=2)).get("status") == "ok":
                break
        except Exception:
            time.sleep(0.5)
    else:
        raise SystemExit("the server did not start")
    print(len(rows), "requests", flush=True)
    with open(f"replies-{shard}.jsonl", "w") as out:
        for n, row in enumerate(rows, 1):
            started = time.time()
            reply = post("/v1/chat/completions", {"model": "g", "messages": [{"role": "user", "content": row["text"]}], "temperature": 0, "top_k": 1, "top_p": 1, "max_tokens": row["limit"], "stream": False})
            t, choice = reply.get("timings") or {}, reply["choices"][0]
            out.write(json.dumps({"key": row["key"], "reply": choice["message"]["content"].strip(), "finish": choice.get("finish_reason"), "seconds": round(time.time() - started, 2)}, ensure_ascii=False) + "\n")
            out.flush()
            print(n, f"prompt {t.get('prompt_n')} + {t.get('cache_n')} from the cache at {t.get('prompt_per_second') or 0:.0f} per s, answer {t.get('predicted_n')} at {t.get('predicted_per_second') or 0:.0f} per s, {choice.get('finish_reason')}, {time.time() - started:.1f} s", flush=True)
    server.terminate()


main()
