"""patch.py <BlackHole.c>: makes BlackHole a test microphone.

"Test Voice" (input) plays voice.f32 from the driver's resources: mono float32 at 48 kHz, mapped, so a voice of hours
does not fill the memory of the audio service. It starts the file from its first sample at the first read after an
unmute of its input, plays it again from the start at its end, and gives silence while it is muted. It starts muted.
The place in the file follows the clock of the driver, which counts on when an app starts its input again, so the voice
stays in step with the call. "Test Headphones" (output) takes the sound and drops it, and says that it is a Bluetooth
device, so an app counts it as headphones.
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

#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

static bool                         gVoiceMuted = true;
static const Float32*               gVoice = NULL;
static UInt64                       gVoiceFrames = 0;
static Float64                      gVoiceOrigin = -1;

static void TestMic_LoadVoice(void)
{
    CFBundleRef bundle = CFBundleGetBundleWithIdentifier(CFSTR(kPlugIn_BundleID));
    CFURLRef url = bundle ? CFBundleCopyResourceURL(bundle, CFSTR("voice"), CFSTR("f32"), NULL) : NULL;
    char path[PATH_MAX];
    Boolean found = url && CFURLGetFileSystemRepresentation(url, true, (UInt8*)path, sizeof(path));
    if (url) { CFRelease(url); }
    int file = found ? open(path, O_RDONLY) : -1;
    struct stat info;
    if (file < 0 || fstat(file, &info) != 0 || info.st_size < (off_t)sizeof(Float32))
    {
        syslog(LOG_WARNING, "Test Voice: no voice.f32");
        if (file >= 0) { close(file); }
        return;
    }
    void* mapped = mmap(NULL, info.st_size, PROT_READ, MAP_PRIVATE, file, 0);
    close(file);
    if (mapped == MAP_FAILED) { syslog(LOG_WARNING, "Test Voice: voice.f32 not mapped"); return; }
    madvise(mapped, info.st_size, MADV_SEQUENTIAL);
    gVoice = mapped;
    gVoiceFrames = info.st_size / sizeof(Float32);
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
    Float64 now = (Float64)gDevice_AnchorHostTime / gDevice_HostTicksPerFrame + inSampleTime;
    if (gVoiceOrigin < 0)
    {
        gVoiceOrigin = now;
        syslog(LOG_NOTICE, "Test Voice: the voice starts at frame %.0f of the clock", now);
    }
    for (UInt32 frame = 0; frame < inFrames; frame++)
    {
        Float64 at = now - gVoiceOrigin + frame;
        Float32 value = at >= 0 ? gVoice[(UInt64)at % gVoiceFrames] : 0;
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
