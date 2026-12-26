"""patch.py <BlackHole.c>: makes BlackHole a test microphone.

"Test Voice" (input) plays voice.f32 from the driver's resources: mono float32 at 48 kHz. It starts the file from its
first sample at the first read after an unmute of its input, and gives silence while it is muted. It starts muted. "Test Headphones"
(output) takes the sound and drops it, and says that it is a Bluetooth device, so an app counts it as headphones.
No process plays the voice, so a tap of the processes of the Mac does not hear it.
"""
import sys
from pathlib import Path

path = Path(sys.argv[1])
source = path.read_text()


def replace(old, new):
    global source
    if source.count(old) != 1:
        sys.exit(f"patch.py: {source.count(old)} matches of {old[:60]!r}")
    source = source.replace(old, new)


replace("static Float32*                     gRingBuffer = NULL;", r'''static Float32*                     gRingBuffer = NULL;

static bool                         gVoiceMuted = true;
static Float32*                     gVoice = NULL;
static UInt64                       gVoiceFrames = 0;
static Float64                      gVoiceOrigin = -1;

static void TestMic_LoadVoice(void)
{
    CFBundleRef bundle = CFBundleGetBundleWithIdentifier(CFSTR(kPlugIn_BundleID));
    CFURLRef url = bundle ? CFBundleCopyResourceURL(bundle, CFSTR("voice"), CFSTR("f32"), NULL) : NULL;
    char path[PATH_MAX];
    Boolean found = url && CFURLGetFileSystemRepresentation(url, true, (UInt8*)path, sizeof(path));
    if (url) { CFRelease(url); }
    FILE* file = found ? fopen(path, "rb") : NULL;
    if (file == NULL) { syslog(LOG_WARNING, "Test Voice: no voice.f32"); return; }
    fseek(file, 0, SEEK_END);
    long size = ftell(file);
    fseek(file, 0, SEEK_SET);
    gVoice = malloc(size);
    gVoiceFrames = gVoice ? fread(gVoice, sizeof(Float32), size / sizeof(Float32), file) : 0;
    fclose(file);
    syslog(LOG_NOTICE, "Test Voice: %llu frames of voice", gVoiceFrames);
}

static void TestMic_Read(Float32* outBuffer, UInt32 inFrames, Float64 inSampleTime)
{
    if (gVoiceMuted || gVoice == NULL)
    {
        gVoiceOrigin = -1;
        vDSP_vclr(outBuffer, 1, inFrames * kNumber_Of_Channels);
        return;
    }
    if (gVoiceOrigin < 0)
    {
        gVoiceOrigin = inSampleTime;
        syslog(LOG_NOTICE, "Test Voice: the voice starts at sample time %.0f", inSampleTime);
    }
    for (UInt32 frame = 0; frame < inFrames; frame++)
    {
        Float64 at = inSampleTime - gVoiceOrigin + frame;
        Float32 value = (at >= 0 && at < gVoiceFrames) ? gVoice[(UInt64)at] : 0;
        for (UInt32 channel = 0; channel < kNumber_Of_Channels; channel++)
        {
            outBuffer[frame * kNumber_Of_Channels + channel] = value;
        }
    }
}''')

replace("	gPlugIn_Host = inHost;\n", "	gPlugIn_Host = inHost;\n	TestMic_LoadVoice();\n")

start = source.index("    // From BlackHole to Application\n")
end = source.index("    // From Application to BlackHole\n")
if source.count("    // From BlackHole to Application\n") != 1 or not start < end:
    sys.exit("patch.py: no single ReadInput branch")
source = source[:start] + '''    // The test voice, in place of the ring buffer.
    if(inOperationID == kAudioServerPlugInIOOperationReadInput)
    {
        TestMic_Read((Float32*)ioMainBuffer, inIOBufferFrameSize, inIOCycleInfo->mInputTime.mSampleTime);
    }

''' + source[end:]

# The device's sample time starts from 0 again when its IO starts again.
replace("        gDevice_AnchorSampleTime = 0;\n", "        gDevice_AnchorSampleTime = 0;\n        gVoiceOrigin = -1;\n")

# Only the input mute of "Test Voice" starts and stops the voice.
replace('''                    if(gMute_Master_Value != (*((const UInt32*)inData) != 0))
                    {
                        gMute_Master_Value = *((const UInt32*)inData) != 0;''', '''                    bool* theMute = inObjectID == kObjectID_Mute_Input_Master ? &gVoiceMuted : &gMute_Master_Value;
                    if(*theMute != (*((const UInt32*)inData) != 0))
                    {
                        *theMute = *((const UInt32*)inData) != 0;''')
replace("*((UInt32*)outData) = gMute_Master_Value ? 1 : 0;",
        "*((UInt32*)outData) = (inObjectID == kObjectID_Mute_Input_Master ? gVoiceMuted : gMute_Master_Value) ? 1 : 0;")

replace('''for the device");
			*((UInt32*)outData) = kAudioDeviceTransportTypeVirtual;''', '''for the device");
			*((UInt32*)outData) = inObjectID == kObjectID_Device2 ? kAudioDeviceTransportTypeBluetooth : kAudioDeviceTransportTypeVirtual;''')

path.write_text(source)
print("patch.py: BlackHole.c is a test microphone")
