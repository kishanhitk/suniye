"""try.py <model server> <requests.jsonl>: starts a model server as the app does and prints how it starts, its answers and its speed.
On a failed start it prints the end code and the last lines of its error output."""
import json
import subprocess
import sys
import time
import urllib.request

BASE = "http://127.0.0.1:18080"


def main():
    program, requests = sys.argv[1], [json.loads(line) for line in open(sys.argv[2])]
    print("==", program, flush=True)
    print(subprocess.run(["xcrun", "vtool", "-show-build", program], capture_output=True, text=True).stdout.split("platform", 1)[-1].strip(), flush=True)
    version = subprocess.run([program, "--version"], capture_output=True, text=True)
    print("--version ends with", version.returncode, flush=True)
    print((version.stdout + version.stderr)[-1500:], flush=True)
    log = open("server.log", "w+")
    started = time.time()
    server = subprocess.Popen([program, "--model", "model/gemma.gguf", "--ctx-size", "16384", "--parallel", "1", "--cache-ram", "512", "--reasoning", "off",
                               "--spec-type", "draft-mtp", "--spec-draft-model", "model/drafter.gguf", "--host", "127.0.0.1", "--port", "18080", "--no-webui"], stdout=log, stderr=log)
    ready = False
    while time.time() - started < 300 and server.poll() is None and not ready:
        try:
            ready = json.load(urllib.request.urlopen(f"{BASE}/health", timeout=2)).get("status") == "ok"
        except Exception:
            time.sleep(0.25)
    if not ready:
        print(f"no answer after {time.time() - started:.1f} s, end code {server.poll()}", flush=True)
        log.flush()
        print(open("server.log").read()[-6000:], flush=True)
        server.kill()
        return 1
    print(f"ready after {time.time() - started:.1f} s", flush=True)
    failed = 0
    for row in requests:
        started = time.time()
        body = {"model": "g", "messages": [{"role": "user", "content": row["text"]}], "temperature": 0, "top_k": 1, "top_p": 1, "max_tokens": row["limit"], "stream": False}
        try:
            reply = json.load(urllib.request.urlopen(urllib.request.Request(f"{BASE}/v1/chat/completions", json.dumps(body).encode(), {"Content-Type": "application/json"}), timeout=900))
        except Exception as error:
            print("request failed:", error, flush=True)
            failed = 1
            continue
        t = reply.get("timings") or {}
        print(f"{time.time() - started:.1f} s, prompt {t.get('prompt_n')} at {t.get('prompt_per_second') or 0:.0f} per s, answer {t.get('predicted_n')} at {t.get('predicted_per_second') or 0:.0f} per s:", reply["choices"][0]["message"]["content"].strip()[:300], flush=True)
    server.terminate()
    log.flush()
    text = open("server.log").read()
    print("\n".join(line for line in text.splitlines() if any(word in line for word in ("ggml_metal_init", "GPU", "offload", "error", "family", "warn")))[:4000], flush=True)
    return failed


sys.exit(main())
