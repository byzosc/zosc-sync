// The sound card that ZoscSync Output shows to iOS while a computer is chosen in the system's list of speakers.
// iOS mixes whatever any app is playing into it; the extension takes it out again with OutputDriverRead and sends it on.
//
// iOS allows exactly one output device here, with the transport type "remote streaming", whose UID is the text of MediaOutputDevice.id.
// What iOS expects beyond the header was learned from ios27-media-device-passthrough by satomasahiro2005 (MIT-0). This is a new implementation.

#ifndef OutputDriver_h
#define OutputDriver_h

#include <CoreAudio/AudioServerPlugIn.h>
#include <stdbool.h>

CF_ASSUME_NONNULL_BEGIN

enum { OutputDriverRate = 48000, OutputDriverChannels = 2 };

/// The interface iOS talks to. `latency` is how many frames later than usual the sound is heard; players hold back their picture by that much.
/// Give the result to AudioServerPlugInRegisterMediaDeviceExtension. Call it once per process: there is no way to take a device back except ending the process.
AudioServerPlugInDriverRef OutputDriverMake(CFStringRef uid, CFStringRef name, UInt32 latency);

/// Takes out up to `frames` frames of interleaved stereo and returns how many there were. For one thread only. Never waits.
UInt32 OutputDriverRead(float *out, UInt32 frames);

/// How many frames were thrown away because nobody took them out in time
UInt64 OutputDriverLost(void);

/// An app is playing into it right now
bool OutputDriverRunning(void);

CF_ASSUME_NONNULL_END

#endif
