"""server.py <llama-server> <out folder> <form>...: sends the requests of a first session with Suniye to its model server.

The server starts as the app starts it: the same arguments, and two output pipes that nobody reads. While a request runs, the
state of the slot is written every 3 seconds, and after 100 seconds the stacks of the server's threads. Forms: app (the
sequence), one (only the second summary, on a new server), nocache (the sequence with no prompt cache), nodraft (with no
drafter), cpu (with no GPU)."""
import json
import subprocess
import sys
import threading
import time
import urllib.request
from pathlib import Path

PORT, KEY = 18080, "test"
BASE = f"http://127.0.0.1:{PORT}"
HEADERS = {"Content-Type": "application/json", "Authorization": f"Bearer {KEY}"}
FORMS = {"app": [], "one": [], "nocache": ["--cache-ram", "0"], "nodraft": [], "cpu": ["-ngl", "0"]}


def call(path, body=None, timeout=5):
    request = urllib.request.Request(BASE + path, json.dumps(body).encode() if body else None, HEADERS)
    return json.load(urllib.request.urlopen(request, timeout=timeout))


def watch(server, out, name, done):
    started, sampled = time.time(), False
    with open(out / "slots.jsonl", "a") as file:
        while not done.wait(3):
            seconds = round(time.time() - started, 1)
            try:
                slot = call("/slots")[0]
                row = {"request": name, "s": seconds, "task": slot.get("id_task"), "busy": slot.get("is_processing"), "next": slot.get("next_token"), "text": (slot.get("generated") or "")[-160:]}
            except Exception as error:
                row = {"request": name, "s": seconds, "error": repr(error)}
            row["ps"] = subprocess.run(["ps", "-o", "pcpu=,rss=,state=,time=", "-p", str(server.pid)], text=True, capture_output=True).stdout.split()
            file.write(json.dumps(row, ensure_ascii=False) + "\n")
            file.flush()
            if seconds > 100 and not sampled:
                sampled = True
                subprocess.run(["sudo", "sample", str(server.pid), "3", "-file", str(out / f"stacks {name}.txt")], capture_output=True)


def run(program, out, form):
    out = out / form
    out.mkdir(parents=True, exist_ok=True)
    arguments = [program, "--model", "model/gemma.gguf", "--ctx-size", "16384", "--parallel", "1", "--cache-ram", "512", "--reasoning", "off"]
    if form != "nodraft":
        arguments += ["--spec-type", "draft-mtp", "--spec-draft-model", "model/drafter.gguf"]
    arguments += [*FORMS[form], "--host", "127.0.0.1", "--port", str(PORT), "--api-key", KEY, "--no-webui", "--log-disable"]
    server = subprocess.Popen(arguments, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    for _ in range(600):
        try:
            if call("/health").get("status") == "ok":
                break
        except Exception:
            time.sleep(0.5)
    else:
        raise SystemExit("the server did not start")
    rows = json.loads(Path("sequence.json").read_text())
    if form == "one":
        rows = [r for r in rows if r["name"].startswith("part 2")][:1]
    for row in rows:
        body = {"model": "Gemma 4 E2B", "messages": [{"role": "user", "content": row["text"]}], "temperature": 0, "top_k": 1, "top_p": 1, "max_tokens": row["limit"], "stream": False}
        if row.get("dry"):
            body |= {"dry_multiplier": 0.8, "dry_penalty_last_n": 256}
        if row.get("stop"):
            body["stop"] = row["stop"]
        for _ in range(3):  # the app counts the tokens of the parts of a request before it sends it
            call("/tokenize", {"content": row["text"]}, 30)
        done, started = threading.Event(), time.time()
        threading.Thread(target=watch, args=(server, out, row["name"], done), daemon=True).start()
        try:
            reply = call("/v1/chat/completions", body, 420)
            t, choice = reply.get("timings") or {}, reply["choices"][0]
            text = choice["message"]["content"]
            result = f"prompt {t.get('prompt_n')} + {t.get('cache_n')} from the cache in {t.get('prompt_ms', 0) / 1000:.1f} s, reply {t.get('predicted_n')} tokens in {t.get('predicted_ms', 0) / 1000:.1f} s, {choice.get('finish_reason')}"
        except Exception as error:
            text, result = "", f"!! {error!r}"
        done.set()
        print(f"{time.strftime('%H:%M:%S')} {form}: {row['name']}: {time.time() - started:.1f} s, {result}", flush=True)
        with open(out / "replies.jsonl", "a") as file:
            file.write(json.dumps({"name": row["name"], "result": result, "reply": text}, ensure_ascii=False) + "\n")
    server.terminate()
    try:
        output, errors = server.communicate(timeout=20)
        (out / "stdout.txt").write_bytes(output), (out / "stderr.txt").write_bytes(errors)
        print(f"{form}: the server wrote {len(output)} bytes to stdout and {len(errors)} bytes to stderr", flush=True)
    except subprocess.TimeoutExpired:
        server.kill()
        print(f"!! {form}: the server did not end", flush=True)


for form in sys.argv[3:]:
    run(sys.argv[1], Path(sys.argv[2]), form)
