"""dictate.py <model server> <16 kHz mono WAV>: one dictation with the Qwen3 speech model, with the arguments and the request of the app."""
import base64
import json
import math
import subprocess
import sys
import time
import urllib.request
import wave

BASE = "http://127.0.0.1:18081"
program, sound = sys.argv[1:3]
with wave.open(sound) as f:
    assert (f.getframerate(), f.getnchannels(), f.getsampwidth()) == (16000, 1, 2)
    seconds = f.getnframes() / 16000
log = open("dictate.log", "w+")
started = time.time()
server = subprocess.Popen([program, "--model", "model/qwen.gguf", "--mmproj", "model/qwen-audio.gguf", "--ctx-size", "4096", "--parallel", "1", "--cache-ram", "0",
                           "--host", "127.0.0.1", "--port", "18081", "--no-webui"], stdout=log, stderr=log)
ready = False
while time.time() - started < 300 and server.poll() is None and not ready:
    try:
        ready = json.load(urllib.request.urlopen(f"{BASE}/health", timeout=2)).get("status") == "ok"
    except Exception:
        time.sleep(0.25)
if not ready:
    print(f"no answer after {time.time() - started:.1f} s, end code {server.poll()}")
    print(open("dictate.log").read()[-4000:])
    server.kill()
    sys.exit(1)
print(f"{program}: ready after {time.time() - started:.1f} s", flush=True)
body = {"model": "qwen3-asr", "temperature": 0, "max_tokens": math.ceil(seconds * 20) + 32, "stream": False, "messages": [
    {"role": "system", "content": ""},
    {"role": "user", "content": [{"type": "input_audio", "input_audio": {"data": base64.b64encode(open(sound, "rb").read()).decode(), "format": "wav"}}]}]}
started = time.time()
reply = json.load(urllib.request.urlopen(urllib.request.Request(f"{BASE}/v1/chat/completions", json.dumps(body).encode(), {"Content-Type": "application/json"}), timeout=900))
print(f"{seconds:.1f} s of speech in {time.time() - started:.1f} s, ends with {reply['choices'][0]['finish_reason']}:", reply["choices"][0]["message"]["content"], flush=True)
server.terminate()
