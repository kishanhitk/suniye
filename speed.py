"""speed.py <device args...>: times the whole-transcript requests of requests.jsonl on this machine -> speed.jsonl.

The server arguments and the request settings are those of the app (LocalGemmaDefaults, LocalGemmaCompletionRequestFactory):
one server for all requests, in their order, so that the second question about a meeting can use the cache of the first.
The app sends "stream": false; this script streams the same request to see the first token. Each line of speed.jsonl
holds the seconds to the first and to the last token, llama-server's own timings, and the highest RSS of llama-server."""
import json
import subprocess
import sys
import threading
import time
import urllib.request
from pathlib import Path

BASE = "http://127.0.0.1:18080"
peak = {"rss_kb": 0, "now_kb": 0}


def watch(pid):
    while True:
        out = subprocess.run(["ps", "-o", "rss=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
        if not out:
            return
        peak["now_kb"] = int(out)
        peak["rss_kb"] = max(peak["rss_kb"], int(out))
        time.sleep(0.2)


def post(path, body):
    request = urllib.request.Request(BASE + path, json.dumps(body).encode(), {"Content-Type": "application/json"})
    return json.load(urllib.request.urlopen(request, timeout=3000))


def stream(body):
    request = urllib.request.Request(BASE + "/v1/chat/completions", json.dumps(body | {"stream": True}).encode(), {"Content-Type": "application/json"})
    started, first, text, timings, finish = time.time(), None, [], {}, None
    with urllib.request.urlopen(request, timeout=3000) as reply:
        for raw in reply:
            line = raw.decode().strip()
            if not line.startswith("data: ") or line == "data: [DONE]":
                continue
            chunk = json.loads(line[6:])
            timings = chunk.get("timings") or timings
            for choice in chunk.get("choices", []):
                piece = (choice.get("delta") or {}).get("content")
                if piece:
                    first = first or time.time()
                    text.append(piece)
                finish = choice.get("finish_reason") or finish
    return started, first, time.time(), "".join(text), timings, finish


def main():
    log = open("server.log", "w")
    arguments = ["server/llama-server", "--model", "model/gemma.gguf", "--ctx-size", "16384", "--parallel", "1", "--cache-ram", "512", "--reasoning", "off",
                 "--spec-type", "draft-mtp", "--spec-draft-model", "model/drafter.gguf", "--host", "127.0.0.1", "--port", "18080", *sys.argv[1:]]
    started = time.time()
    server = subprocess.Popen(arguments, stdout=log, stderr=log)
    threading.Thread(target=watch, args=(server.pid,), daemon=True).start()
    for _ in range(1200):
        try:
            if json.load(urllib.request.urlopen(f"{BASE}/health", timeout=2)).get("status") == "ok":
                break
        except Exception:
            time.sleep(0.5)
    else:
        raise SystemExit("the server did not start")
    ready = time.time() - started
    print(f"server ready in {ready:.1f} s, rss {peak['now_kb'] // 1024} MB, arguments {' '.join(sys.argv[1:]) or '(app)'}", flush=True)
    out = open("speed.jsonl", "a")
    for row in map(json.loads, Path("requests.jsonl").read_text().splitlines()):
        t0 = time.time()
        tokens = len(post("/tokenize", {"content": row["text"]})["tokens"])
        counted = time.time() - t0
        body = {"model": "g", "messages": [{"role": "user", "content": row["text"]}], "temperature": 0, "top_k": 1, "top_p": 1, "max_tokens": row["limit"]}
        begin, first, end, text, t, finish = stream(body)
        result = {
            "device": " ".join(sys.argv[1:]) or "app", "meeting": row["meeting"], "question": row["question"], "characters": len(row["text"]), "tokens": tokens,
            "tokenize_s": round(counted, 2), "first_token_s": round((first or end) - begin, 2), "last_token_s": round(end - begin, 2),
            "prompt_n": t.get("prompt_n"), "cache_n": t.get("cache_n"), "prompt_ms": t.get("prompt_ms"), "predicted_n": t.get("predicted_n"), "predicted_ms": t.get("predicted_ms"),
            "finish": finish, "app_timeout_s": round(120 + len(row["text"]) / 80, 1), "rss_peak_mb": peak["rss_kb"] // 1024, "server_ready_s": round(ready, 1), "answer": text[:300],
        }
        out.write(json.dumps(result, ensure_ascii=False) + "\n")
        out.flush()
        print(json.dumps({k: v for k, v in result.items() if k != "answer"}), flush=True)
    server.terminate()
    server.wait()
    time.sleep(1)
    print(f"highest rss of llama-server: {peak['rss_kb'] // 1024} MB", flush=True)


main()
