# A call with two sides

Records calls in the app with "You" on the microphone and the others in the call, on GitHub machines only.

- `testmic/`: a patch of BlackHole (GPL-3.0, cloned at a fixed commit on the machine) that makes two devices. "Test Voice" is a microphone that plays a file from the driver's own bundle; no process plays it, so the app's tap of the Mac's processes does not hear it. "Test Headphones" is an output that says it is Bluetooth, so the app counts the call as on headphones.
- `mic`: starts the voice and the call at the same moment.
- `prepare.py`: the voice and the call of one test call; with `echo` the voice also holds the call, 40 ms later and 14 dB lower.
- `score.py`: the sources in each recorded track, then lines on the wrong side, pairs in the wrong order, replies above their question, lost and extra words, for the live and the final transcript.
- `two.sh`: installs a release (or `tip`), goes through the onboarding and records the calls.
- `calls/`: C2 and C5 of the test calls, each side as AAC.
