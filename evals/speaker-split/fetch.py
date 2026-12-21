"""Downloads and checks the data of the speaker split eval.

  python3 -I fetch.py list <dev|test>
  python3 -I fetch.py models <data folder>
  python3 -I fetch.py meeting <data folder> <dev|test> <headset|array> <meeting>

Every downloaded file is untrusted. It is checked before it replaces any file,
and a file that fails a check is deleted; the command then exits with status 1.
Before each download the free disk must stay at least SPEAKER_EVAL_MIN_FREE_GB
(default and least value 1) above the file's size.
"""

import hashlib
import http.client
import math
import os
import shutil
import struct
import sys
import tarfile
import time
import urllib.error
import urllib.request

AMI = "https://groups.inf.ed.ac.uk/ami/AMICorpusMirror/amicorpus"
REFS = "https://raw.githubusercontent.com/BUTSpeechFIT/AMI-diarization-setup/2509d8933721023fab4def2618aabd5c28eb82e9"
FLUID_REVISION = "df2625ac79a7ac6b65ad868fee6d80f320da4232"
FLUID_REPO_FOLDER = os.path.join("fluidaudio", "speaker-diarization")
STREAMS = {"headset": "Mix-Headset", "array": "Array1-01"}
MEETINGS = {
    "dev": ["IS1008a", "ES2011a", "TS3004a", "IB4001"],
    "test": [f"{series}{part}" for series in ["IS1009", "ES2004", "TS3003", "EN2002"] for part in "abcd"],
}
HERE = os.path.dirname(os.path.abspath(__file__))
SAMPLE_RATE = 16000


class CheckFailed(Exception):
    pass


def min_free():
    return max(1.0, float(os.environ.get("SPEAKER_EVAL_MIN_FREE_GB", "1"))) * 1024**3


def require_free(folder, size):
    free = shutil.disk_usage(folder).free
    if free - size < min_free():
        raise CheckFailed(f"{size / 1e6:.0f} MB more would leave {(free - size) / 1024**3:.2f} GB free, under the floor")


def open_url(request, tries=40):
    """urlopen that tries again 5 s after a server error or a lost connection:
    the AMI mirror answers 503 to many requests."""
    for _ in range(tries - 1):
        try:
            return urllib.request.urlopen(request, timeout=60)
        except urllib.error.HTTPError as error:
            if error.code < 500:
                raise
        except urllib.error.URLError:
            pass
        time.sleep(5)
    return urllib.request.urlopen(request, timeout=60)


def content_length(url):
    with open_url(urllib.request.Request(url, method="HEAD")) as response:
        length = response.headers.get("Content-Length")
    if length is None or not length.isdigit():
        raise CheckFailed(f"{url} sends no Content-Length")
    return int(length)


def download(url, path):
    """Writes `url` to `path`, and checks its byte count against the
    server's Content-Length. Leaves no file when it fails."""
    size = content_length(url)
    require_free(os.path.dirname(path), size)
    written = 0
    try:
        with open_url(url) as response, open(path, "wb") as out:
            while chunk := response.read(1 << 20):
                written += len(chunk)
                if written > size:
                    break
                out.write(chunk)
        if written != size:
            raise CheckFailed(f"{url}: {written} bytes, {size} expected")
    except BaseException:
        if os.path.exists(path):
            os.remove(path)
        raise


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        while chunk := f.read(1 << 20):
            digest.update(chunk)
    return digest.hexdigest()


def wav_duration(path):
    """Seconds of a 16 kHz mono 16-bit PCM WAV, after walking its chunks."""
    size = os.path.getsize(path)
    with open(path, "rb") as f:
        head = f.read(12)
        if len(head) != 12 or head[:4] != b"RIFF" or head[8:] != b"WAVE":
            raise CheckFailed("not a RIFF WAVE file")
        form = None
        while True:
            header = f.read(8)
            if len(header) < 8:
                raise CheckFailed("no data chunk")
            name, length = header[:4], struct.unpack("<I", header[4:])[0]
            start = f.tell()
            if start + length > size:
                raise CheckFailed(f"chunk {name!r} runs past the end of the file")
            if name == b"fmt ":
                if length < 16:
                    raise CheckFailed("short fmt chunk")
                form = struct.unpack("<HHIIHH", f.read(16))
            elif name == b"data":
                if form is None:
                    raise CheckFailed("data chunk before fmt chunk")
                tag, channels, rate, _, _, bits = form
                if (tag, channels, rate, bits) != (1, 1, SAMPLE_RATE, 16):
                    raise CheckFailed(f"format {tag}, {channels} channels, {rate} Hz, {bits} bits")
                return length / (2 * SAMPLE_RATE)
            f.seek(start + length + (length & 1))


def read_lines(path):
    try:
        with open(path, encoding="utf-8") as f:
            return [line.split() for line in f if line.strip()]
    except UnicodeDecodeError:
        raise CheckFailed(f"{os.path.basename(path)} is not UTF-8") from None


def times(fields):
    try:
        return float(fields[0]), float(fields[1])
    except ValueError:
        raise CheckFailed(f"bad times {' '.join(fields)}") from None


def check_rttm(path, meeting, seconds):
    lines = read_lines(path)
    if not lines:
        raise CheckFailed("empty RTTM")
    for fields in lines:
        if len(fields) != 10 or fields[0] != "SPEAKER" or fields[1] != meeting:
            raise CheckFailed(f"bad RTTM line {' '.join(fields)}")
        start, duration = times(fields[3:5])
        if not (math.isfinite(start) and math.isfinite(duration) and start >= 0 and duration > 0 and start + duration <= seconds + 2):
            raise CheckFailed(f"RTTM times outside the audio: {' '.join(fields)}")


def check_uem(path, meeting, seconds):
    lines = read_lines(path)
    if len(lines) != 1 or len(lines[0]) != 4 or lines[0][0] != meeting:
        raise CheckFailed("the UEM must be one line for the meeting")
    start, end = times(lines[0][2:4])
    if not (math.isfinite(start) and math.isfinite(end) and 0 <= start < end):
        raise CheckFailed("bad UEM times")
    if abs(end - seconds) > 2:
        raise CheckFailed(f"UEM ends at {end:.1f} s, the audio at {seconds:.1f} s")


def fetch_meeting(data, split, stream, meeting):
    """Downloads into `.new` files, checks them, and only then gives them their
    names: `audio/<stream>/<meeting>.wav` and `refs/<meeting>.rttm` and `.uem`.
    A failed download removes only new files; a failed check removes all three."""
    if meeting not in MEETINGS[split]:
        raise CheckFailed(f"{meeting} is not in the {split} set")
    audio_dir, refs_dir = os.path.join(data, "audio", stream), os.path.join(data, "refs")
    os.makedirs(audio_dir, exist_ok=True)
    os.makedirs(refs_dir, exist_ok=True)
    targets = {
        os.path.join(audio_dir, f"{meeting}.wav"): f"{AMI}/{meeting}/audio/{meeting}.{STREAMS[stream]}.wav",
        os.path.join(refs_dir, f"{meeting}.rttm"): f"{REFS}/only_words/rttms/{split}/{meeting}.rttm",
        os.path.join(refs_dir, f"{meeting}.uem"): f"{REFS}/uems/{split}/{meeting}.uem",
    }
    paths = {}
    try:
        for target, url in targets.items():
            if os.path.exists(target):
                paths[target] = target
            else:
                download(url, target + ".new")
                paths[target] = target + ".new"
    except BaseException:
        for target, path in paths.items():
            if path != target:
                os.remove(path)
        raise
    try:
        wav, rttm, uem = list(paths.values())
        seconds = wav_duration(wav)
        check_rttm(rttm, meeting, seconds)
        check_uem(uem, meeting, seconds)
    except CheckFailed:
        for path in paths.values():
            os.remove(path)
        raise
    for target, path in paths.items():
        os.replace(path, target)


def fetch_models(data):
    """`models.txt`: one `<path under models/> <url> <sha256>` line per file."""
    models = os.path.abspath(os.path.join(data, "models"))
    with open(os.path.join(HERE, "models.txt"), encoding="utf-8") as f:
        entries = [line.split() for line in f if line.strip() and not line.startswith("#")]
    if not hasattr(tarfile, "data_filter") and any(name.endswith(".tar.bz2") for name, _, _ in entries):
        raise CheckFailed("extracting the archives needs tarfile.data_filter (Python 3.9.17+, 3.10.12+, 3.11.4+ or 3.12+)")
    for name, url, digest in entries:
        path = os.path.normpath(os.path.join(models, name))
        if not path.startswith(models + os.sep):
            raise CheckFailed(f"bad path {name}")
        os.makedirs(os.path.dirname(path), exist_ok=True)
        if not os.path.exists(path):
            download(url, path + ".new")
            if sha256(path + ".new") != digest:
                os.remove(path + ".new")
                raise CheckFailed(f"{name}: SHA-256 differs from models.txt")
            os.replace(path + ".new", path)
        elif sha256(path) != digest:
            raise CheckFailed(f"{name}: SHA-256 differs from models.txt; delete it to download it again")
        if name.endswith(".tar.bz2"):
            with tarfile.open(path, "r:bz2") as archive:
                archive.extractall(os.path.dirname(path), filter="data")
    with open(os.path.join(models, FLUID_REPO_FOLDER, ".fluidaudio-revision"), "w", encoding="utf-8") as f:
        f.write(FLUID_REVISION)


def main(args):
    try:
        if args[:1] == ["list"] and len(args) == 2:
            print(" ".join(MEETINGS[args[1]]))
        elif args[:1] == ["models"] and len(args) == 2:
            fetch_models(args[1])
        elif args[:1] == ["meeting"] and len(args) == 5:
            fetch_meeting(args[1], args[2], args[3], args[4])
        else:
            print(__doc__, file=sys.stderr)
            return 2
    except (CheckFailed, OSError, http.client.HTTPException) as error:
        print(f"fetch.py: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
