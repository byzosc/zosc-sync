#include "OutputDriver.h"
#include <CoreFoundation/CFPlugInCOM.h>
#include <mach/mach_time.h>
#include <stdatomic.h>
#include <string.h>

enum { kPlugIn = kAudioObjectPlugInObject, kDevice = 2, kStream = 3 };
// These two are only in the Mac's AudioHardware.h, but iOS asks for them as well
enum { kStreamConfiguration = 'slay', kPreferredChannelLayout = 'srnd' };
// How often the clock is announced. The header asks for at least 10923 frames.
enum { kPeriod = 16384 };

static AudioServerPlugInDriverInterface gInterface;
static AudioServerPlugInDriverInterface *gInterfaceRef = &gInterface;
static CFStringRef gUID, gName;
static UInt32 gLatency;
static _Atomic UInt32 gReferences = 1, gClients = 0;

// MARK: The way out: one thread of iOS writes, one thread of ours reads, and neither ever waits for the other

enum { kRoom = 1 << 15 }; // about 0.7 seconds
static float gRing[kRoom * OutputDriverChannels];
static _Atomic UInt64 gWritten, gRead, gLost;

static void put(const float *in, UInt32 n) {
    UInt64 w = atomic_load_explicit(&gWritten, memory_order_relaxed), r = atomic_load_explicit(&gRead, memory_order_acquire);
    if (n > kRoom - (w - r)) { atomic_fetch_add_explicit(&gLost, n, memory_order_relaxed); return; }
    UInt32 at = (UInt32)(w % kRoom), first = n < kRoom - at ? n : kRoom - at;
    memcpy(gRing + at * OutputDriverChannels, in, first * OutputDriverChannels * sizeof(float));
    memcpy(gRing, in + first * OutputDriverChannels, (n - first) * OutputDriverChannels * sizeof(float));
    atomic_store_explicit(&gWritten, w + n, memory_order_release);
}

UInt32 OutputDriverRead(float *out, UInt32 frames) {
    UInt64 r = atomic_load_explicit(&gRead, memory_order_relaxed), w = atomic_load_explicit(&gWritten, memory_order_acquire);
    UInt32 n = w - r < frames ? (UInt32)(w - r) : frames, at = (UInt32)(r % kRoom), first = n < kRoom - at ? n : kRoom - at;
    memcpy(out, gRing + at * OutputDriverChannels, first * OutputDriverChannels * sizeof(float));
    memcpy(out + first * OutputDriverChannels, gRing, (n - first) * OutputDriverChannels * sizeof(float));
    atomic_store_explicit(&gRead, r + n, memory_order_release); return n;
}
UInt64 OutputDriverLost(void) { return atomic_load(&gLost); }
bool OutputDriverRunning(void) { return atomic_load(&gClients) > 0; }

// MARK: What it is. One place answers "is there such a property", "how big is it" and "what is it", so the three can never disagree

typedef struct {
    UInt32 size;
    bool text; // a CFStringRef, which the caller gets a reference to
    union { UInt32 u[2]; Float64 rate; CFStringRef s; AudioValueRange range; AudioStreamBasicDescription format; AudioStreamRangedDescription ranged; AudioBufferList buffers; AudioChannelLayout layout; } v;
} Answer;

static bool number(Answer *a, UInt32 v) { a->size = sizeof(UInt32); a->v.u[0] = v; return true; }
static bool words(Answer *a, CFStringRef s) { a->size = sizeof(CFStringRef); a->text = true; a->v.s = s; return true; }
static bool nothing(Answer *a) { a->size = 0; return true; }

static AudioStreamBasicDescription format(void) {
    UInt32 frame = sizeof(float) * OutputDriverChannels;
    return (AudioStreamBasicDescription){ .mSampleRate = OutputDriverRate, .mFormatID = kAudioFormatLinearPCM, .mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, .mBytesPerPacket = frame, .mFramesPerPacket = 1, .mBytesPerFrame = frame, .mChannelsPerFrame = OutputDriverChannels, .mBitsPerChannel = 32 };
}

static bool plugIn(AudioObjectPropertySelector what, UInt32 qualifierSize, const void *qualifier, Answer *a) {
    switch (what) {
        case kAudioObjectPropertyBaseClass: return number(a, kAudioObjectClassID);
        case kAudioObjectPropertyClass: return number(a, kAudioPlugInClassID);
        case kAudioObjectPropertyOwner: return number(a, kAudioObjectUnknown);
        case kAudioObjectPropertyManufacturer: return words(a, CFSTR("ZoscSync"));
        case kAudioObjectPropertyOwnedObjects: case kAudioPlugInPropertyDeviceList: return number(a, kDevice);
        case kAudioPlugInPropertyTranslateUIDToDevice: {
            CFStringRef uid = qualifier && qualifierSize == sizeof(CFStringRef) ? *(const CFStringRef *)qualifier : NULL;
            return number(a, uid && gUID && CFEqual(uid, gUID) ? kDevice : kAudioObjectUnknown);
        }
        default: return false;
    }
}

static bool device(AudioObjectPropertySelector what, bool input, Answer *a) {
    switch (what) {
        case kAudioObjectPropertyBaseClass: return number(a, kAudioObjectClassID);
        case kAudioObjectPropertyClass: return number(a, kAudioDeviceClassID);
        case kAudioObjectPropertyOwner: return number(a, kPlugIn);
        case kAudioObjectPropertyName: return words(a, gName);
        case kAudioObjectPropertyManufacturer: return words(a, CFSTR("ZoscSync"));
        case kAudioDevicePropertyDeviceUID: return words(a, gUID);
        case kAudioDevicePropertyModelUID: return words(a, CFSTR("com.zosc.oscsync.output"));
        case kAudioDevicePropertyTransportType: return number(a, kAudioDeviceTransportTypeRemoteStreaming);
        case kAudioDevicePropertyRelatedDevices: return number(a, kDevice);
        case kAudioDevicePropertyClockDomain: return number(a, 0);
        case kAudioDevicePropertyDeviceIsAlive: return number(a, 1);
        case kAudioDevicePropertyDeviceIsRunning: return number(a, OutputDriverRunning());
        // Only when someone picks it. As a default device it would catch the sound of apps that never asked for it.
        case kAudioDevicePropertyDeviceCanBeDefaultDevice: case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice: return number(a, 0);
        case kAudioDevicePropertyLatency: return number(a, gLatency);
        case kAudioDevicePropertySafetyOffset: return number(a, 512);
        case kAudioDevicePropertyIsHidden: return number(a, 0);
        case kAudioDevicePropertyZeroTimeStampPeriod: return number(a, kPeriod);
        case kAudioDevicePropertyNominalSampleRate: a->size = sizeof(Float64); a->v.rate = OutputDriverRate; return true;
        case kAudioDevicePropertyAvailableNominalSampleRates: a->size = sizeof(AudioValueRange); a->v.range = (AudioValueRange){ OutputDriverRate, OutputDriverRate }; return true;
        case kAudioDevicePropertyPreferredChannelsForStereo: a->size = 2 * sizeof(UInt32); a->v.u[0] = 1; a->v.u[1] = 2; return true;
        case kAudioObjectPropertyOwnedObjects: case kAudioDevicePropertyStreams: return input ? nothing(a) : number(a, kStream);
        case kAudioObjectPropertyControlList: return nothing(a);
        case kStreamConfiguration:
            a->size = input ? offsetof(AudioBufferList, mBuffers) : sizeof(AudioBufferList); a->v.buffers.mNumberBuffers = input ? 0 : 1; a->v.buffers.mBuffers[0] = (AudioBuffer){ .mNumberChannels = OutputDriverChannels }; return true;
        case kPreferredChannelLayout: a->size = offsetof(AudioChannelLayout, mChannelDescriptions); a->v.layout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo; return true;
        default: return false;
    }
}

static bool stream(AudioObjectPropertySelector what, Answer *a) {
    switch (what) {
        case kAudioObjectPropertyBaseClass: return number(a, kAudioObjectClassID);
        case kAudioObjectPropertyClass: return number(a, kAudioStreamClassID);
        case kAudioObjectPropertyOwner: return number(a, kDevice);
        case kAudioObjectPropertyOwnedObjects: return nothing(a);
        case kAudioStreamPropertyIsActive: return number(a, 1);
        case kAudioStreamPropertyDirection: return number(a, 0); // 0 = output
        case kAudioStreamPropertyTerminalType: return number(a, kAudioStreamTerminalTypeSpeaker);
        case kAudioStreamPropertyStartingChannel: return number(a, 1);
        case kAudioStreamPropertyLatency: return number(a, 0);
        case kAudioStreamPropertyVirtualFormat: case kAudioStreamPropertyPhysicalFormat: a->size = sizeof(AudioStreamBasicDescription); a->v.format = format(); return true;
        case kAudioStreamPropertyAvailableVirtualFormats: case kAudioStreamPropertyAvailablePhysicalFormats:
            a->size = sizeof(AudioStreamRangedDescription); a->v.ranged = (AudioStreamRangedDescription){ format(), { OutputDriverRate, OutputDriverRate } }; return true;
        default: return false;
    }
}

static bool ask(AudioObjectID o, const AudioObjectPropertyAddress *p, UInt32 qualifierSize, const void *qualifier, Answer *a) {
    memset(a, 0, sizeof *a);
    return o == kPlugIn ? plugIn(p->mSelector, qualifierSize, qualifier, a) : o == kDevice ? device(p->mSelector, p->mScope == kAudioObjectPropertyScopeInput, a) : o == kStream && stream(p->mSelector, a);
}

static bool settable(AudioObjectID o, AudioObjectPropertySelector what) { return (o == kDevice && what == kAudioDevicePropertyNominalSampleRate) || (o == kStream && what == kAudioStreamPropertyIsActive); }

static Boolean HasProperty(AudioServerPlugInDriverRef d, AudioObjectID o, pid_t client, const AudioObjectPropertyAddress *p) { Answer a; return p && ask(o, p, 0, NULL, &a); }

static OSStatus IsPropertySettable(AudioServerPlugInDriverRef d, AudioObjectID o, pid_t client, const AudioObjectPropertyAddress *p, Boolean *out) {
    Answer a; if (!p || !out) return kAudioHardwareIllegalOperationError; if (!ask(o, p, 0, NULL, &a)) return kAudioHardwareUnknownPropertyError; *out = settable(o, p->mSelector); return noErr;
}

static OSStatus GetPropertyDataSize(AudioServerPlugInDriverRef d, AudioObjectID o, pid_t client, const AudioObjectPropertyAddress *p, UInt32 qn, const void *q, UInt32 *out) {
    Answer a; if (!p || !out) return kAudioHardwareIllegalOperationError; if (!ask(o, p, qn, q, &a)) return kAudioHardwareUnknownPropertyError; *out = a.size; return noErr;
}

static OSStatus GetPropertyData(AudioServerPlugInDriverRef d, AudioObjectID o, pid_t client, const AudioObjectPropertyAddress *p, UInt32 qn, const void *q, UInt32 room, UInt32 *size, void *out) {
    Answer a; if (!p || !size || !out) return kAudioHardwareIllegalOperationError; if (!ask(o, p, qn, q, &a)) return kAudioHardwareUnknownPropertyError;
    if (room < a.size) return kAudioHardwareBadPropertySizeError;
    if (a.text && a.v.s) CFRetain(a.v.s);
    memcpy(out, &a.v, a.size); *size = a.size; return noErr;
}

/// There is one sample rate and one stream, always on. Asking for just that is fine, anything else is not.
static OSStatus SetPropertyData(AudioServerPlugInDriverRef d, AudioObjectID o, pid_t client, const AudioObjectPropertyAddress *p, UInt32 qn, const void *q, UInt32 size, const void *in) {
    if (!p) return kAudioHardwareIllegalOperationError; if (!settable(o, p->mSelector)) return kAudioHardwareUnknownPropertyError; if (o == kStream) return noErr;
    if (!in || size != sizeof(Float64)) return kAudioHardwareBadPropertySizeError; return *(const Float64 *)in == OutputDriverRate ? noErr : kAudioHardwareIllegalOperationError;
}

// MARK: Its clock, which is the phone's own

static _Atomic UInt64 gStart, gSeed = 1;

static Float64 ticksPerFrame(void) { static mach_timebase_info_data_t t; if (!t.denom) mach_timebase_info(&t); return 1e9 * t.denom / t.numer / OutputDriverRate; }

static OSStatus GetZeroTimeStamp(AudioServerPlugInDriverRef d, AudioObjectID o, UInt32 client, Float64 *sample, UInt64 *host, UInt64 *seed) {
    if (o != kDevice) return kAudioHardwareBadObjectError;
    UInt64 start = atomic_load(&gStart), now = mach_absolute_time(), periods = now > start ? (UInt64)((now - start) / (ticksPerFrame() * kPeriod)) : 0;
    *sample = (Float64)(periods * kPeriod); *host = start + (UInt64)(periods * kPeriod * ticksPerFrame()); *seed = atomic_load(&gSeed); return noErr;
}

/// The first one starts the clock anew. The seed tells iOS that times from before don't count any more; it must not change while sound is running.
static OSStatus StartIO(AudioServerPlugInDriverRef d, AudioObjectID o, UInt32 client) {
    if (o != kDevice) return kAudioHardwareBadObjectError;
    if (atomic_fetch_add(&gClients, 1) == 0) { atomic_store(&gStart, mach_absolute_time()); atomic_fetch_add(&gSeed, 1); }
    return noErr;
}
static OSStatus StopIO(AudioServerPlugInDriverRef d, AudioObjectID o, UInt32 client) {
    if (o != kDevice) return kAudioHardwareBadObjectError;
    UInt32 n = atomic_load(&gClients); while (n > 0 && !atomic_compare_exchange_weak(&gClients, &n, n - 1)) {}
    return noErr;
}

// MARK: The sound

static OSStatus WillDoIOOperation(AudioServerPlugInDriverRef d, AudioObjectID o, UInt32 client, UInt32 operation, Boolean *will, Boolean *inPlace) {
    if (o != kDevice) return kAudioHardwareBadObjectError; if (will) *will = operation == kAudioServerPlugInIOOperationWriteMix; if (inPlace) *inPlace = true; return noErr;
}
static OSStatus BeginIOOperation(AudioServerPlugInDriverRef d, AudioObjectID o, UInt32 client, UInt32 operation, UInt32 frames, const AudioServerPlugInIOCycleInfo *cycle) { return noErr; }
static OSStatus DoIOOperation(AudioServerPlugInDriverRef d, AudioObjectID o, AudioObjectID s, UInt32 client, UInt32 operation, UInt32 frames, const AudioServerPlugInIOCycleInfo *cycle, void *main, void *secondary) {
    if (o != kDevice) return kAudioHardwareBadObjectError; if (operation == kAudioServerPlugInIOOperationWriteMix && main) put(main, frames); return noErr;
}
static OSStatus EndIOOperation(AudioServerPlugInDriverRef d, AudioObjectID o, UInt32 client, UInt32 operation, UInt32 frames, const AudioServerPlugInIOCycleInfo *cycle) { return noErr; }

// MARK: The rest of the interface

static HRESULT QueryInterface(void *d, REFIID bytes, LPVOID *out) {
    if (!out) return E_POINTER; CFUUIDRef id = CFUUIDCreateFromUUIDBytes(NULL, bytes); bool ours = CFEqual(id, IUnknownUUID) || CFEqual(id, kAudioServerPlugInDriverInterfaceUUID); CFRelease(id);
    if (!ours) { *out = NULL; return E_NOINTERFACE; } atomic_fetch_add(&gReferences, 1); *out = &gInterfaceRef; return S_OK;
}
static ULONG AddRef(void *d) { return atomic_fetch_add(&gReferences, 1) + 1; }
static ULONG Release(void *d) { UInt32 n = atomic_load(&gReferences); while (n > 0 && !atomic_compare_exchange_weak(&gReferences, &n, n - 1)) {} return n > 0 ? n - 1 : 0; }
static OSStatus Initialize(AudioServerPlugInDriverRef d, AudioServerPlugInHostRef host) { return noErr; }
static OSStatus CreateDevice(AudioServerPlugInDriverRef d, CFDictionaryRef description, const AudioServerPlugInClientInfo *client, AudioObjectID *out) { return kAudioHardwareUnsupportedOperationError; }
static OSStatus DestroyDevice(AudioServerPlugInDriverRef d, AudioObjectID o) { return kAudioHardwareUnsupportedOperationError; }
static OSStatus DeviceClient(AudioServerPlugInDriverRef d, AudioObjectID o, const AudioServerPlugInClientInfo *client) { return o == kDevice ? noErr : kAudioHardwareBadObjectError; }
static OSStatus ConfigurationChange(AudioServerPlugInDriverRef d, AudioObjectID o, UInt64 action, void *info) { return noErr; }

AudioServerPlugInDriverRef OutputDriverMake(CFStringRef uid, CFStringRef name, UInt32 latency) {
    gUID = CFStringCreateCopy(NULL, uid); gName = CFStringCreateCopy(NULL, name); gLatency = latency;
    gInterface = (AudioServerPlugInDriverInterface){ .QueryInterface = QueryInterface, .AddRef = AddRef, .Release = Release, .Initialize = Initialize, .CreateDevice = CreateDevice, .DestroyDevice = DestroyDevice, .AddDeviceClient = DeviceClient, .RemoveDeviceClient = DeviceClient, .PerformDeviceConfigurationChange = ConfigurationChange, .AbortDeviceConfigurationChange = ConfigurationChange,
        .HasProperty = HasProperty, .IsPropertySettable = IsPropertySettable, .GetPropertyDataSize = GetPropertyDataSize, .GetPropertyData = GetPropertyData, .SetPropertyData = SetPropertyData, .StartIO = StartIO, .StopIO = StopIO, .GetZeroTimeStamp = GetZeroTimeStamp, .WillDoIOOperation = WillDoIOOperation, .BeginIOOperation = BeginIOOperation, .DoIOOperation = DoIOOperation, .EndIOOperation = EndIOOperation };
    return &gInterfaceRef;
}
