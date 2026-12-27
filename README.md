# A call with two sides

Records calls in the app with "You" on the microphone and the others in the call, on GitHub machines only.

- `testmic/`: a patch of BlackHole (GPL-3.0, cloned at a fixed commit on the machine) that makes two devices. "Test Voice" is a microphone that plays a file from the driver's own bundle, mapped and on the clock of the driver; no process plays it, so the app's tap of the Mac's processes does not hear it. "Test Headphones" is an output that says it is Bluetooth, so the app counts the call as on headphones.
- `mic`: starts the voice and the call at the same moment.
- `prepare.py`: the voice and the call of one test call; with `echo` the voice also holds the call, 40 ms later and 14 dB lower.
- `score.py`: the sources in each recorded track, then lines on the wrong side, pairs in the wrong order, replies above their question, lost and extra words, for the live and the final transcript.
- `long.py`: one long session of test calls: a first call, C2, C5 and C6 in turn, and a second call near the end.
- `long_score.py`: the scores of `score.py` for each part, each hour and the whole long session, up to the end of the recording.
- `monitor.py`: memory, CPU, folder size and how far the newest line is behind, during a long recording.
- `ping.py`: the longest time that the main thread of the app gives no answer after a press of Stop.
- `quiet.py`: a voice with no speech for the test microphone (noise or silence) and a silent call.
- `call/call.html`: a browser call: the page holds one microphone and plays a tone below the sound level of the app.
- `two.sh`: installs a release (or `tip`), goes through the onboarding and records the calls.
- `calls/`: C1, C2, C5, C6, C7 and C8 of the test calls, each side as AAC.
