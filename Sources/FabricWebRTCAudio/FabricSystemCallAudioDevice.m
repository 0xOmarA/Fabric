#import "FabricWebRTCAudio.h"
#import <CoreAudio/CoreAudio.h>
#import <os/log.h>
#include <stdatomic.h>

AudioStreamBasicDescription FabricCallAudioFormat(void) {
    return (AudioStreamBasicDescription){
        .mSampleRate = 48000,
        .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
        .mBytesPerPacket = sizeof(int16_t),
        .mFramesPerPacket = 1,
        .mBytesPerFrame = sizeof(int16_t),
        .mChannelsPerFrame = 1,
        .mBitsPerChannel = 16,
    };
}

typedef struct {
    AudioUnit unit;
    RTC_OBJC_TYPE(RTCAudioDeviceGetPlayoutDataBlock) playout;
    RTC_OBJC_TYPE(RTCAudioDeviceDeliverRecordedDataBlock) recording;
    int16_t *input;
    UInt32 inputCapacity;
    atomic_bool playing;
} CallAudioIO;

static OSStatus Render(void *context, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time,
                       UInt32 bus, UInt32 frames, AudioBufferList *buffers) {
    CallAudioIO *io = context;
    if (buffers->mNumberBuffers == 1 && buffers->mBuffers[0].mNumberChannels == 1 &&
        buffers->mBuffers[0].mData && buffers->mBuffers[0].mDataByteSize == sizeof(int16_t) * frames &&
        atomic_load_explicit(&io->playing, memory_order_relaxed) &&
        io->playout(flags, time, bus, frames, buffers) == noErr) {
        return noErr;
    }
    for (UInt32 index = 0; index < buffers->mNumberBuffers; index++) {
        AudioBuffer buffer = buffers->mBuffers[index];
        if (buffer.mData) {
            memset(buffer.mData, 0, buffer.mDataByteSize);
        }
    }
    *flags |= kAudioUnitRenderAction_OutputIsSilence;
    return noErr;
}

static OSStatus Capture(void *context, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time,
                        UInt32 bus, UInt32 frames, AudioBufferList *unused) {
    CallAudioIO *io = context;
    if (frames > io->inputCapacity) {
        return kAudioUnitErr_TooManyFramesToProcess;
    }
    AudioBufferList buffers = { 1, { { 1, (UInt32)(sizeof(int16_t) * frames), io->input } } };
    OSStatus status = AudioUnitRender(io->unit, flags, time, bus, frames, &buffers);
    if (status != noErr) {
        return status;
    }
    return io->recording(flags, time, bus, frames, &buffers, NULL, nil);
}

static OSStatus ConfigureUnit(CallAudioIO *io, BOOL duplex) {
    AudioComponentDescription description = {
        .componentType = kAudioUnitType_Output,
        .componentSubType = duplex ? kAudioUnitSubType_VoiceProcessingIO : kAudioUnitSubType_DefaultOutput,
        .componentManufacturer = kAudioUnitManufacturer_Apple,
    };
    AudioComponent component = AudioComponentFindNext(NULL, &description);
    if (component == NULL) {
        return kAudioUnitErr_FailedInitialization;
    }
    OSStatus status = AudioComponentInstanceNew(component, &io->unit);
    if (status != noErr) {
        return status;
    }
    AudioStreamBasicDescription format = FabricCallAudioFormat();
    AURenderCallbackStruct output = { Render, io };
    status = AudioUnitSetProperty(io->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0,
                                  &format, sizeof(format));
    if (status == noErr) {
        status = AudioUnitSetProperty(io->unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0,
                                      &output, sizeof(output));
    }
    if (status != noErr || !duplex) {
        return status;
    }
    UInt32 enabled = 1;
    status = AudioUnitSetProperty(io->unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1,
                                  &enabled, sizeof(enabled));
    if (status == noErr) {
        status = AudioUnitSetProperty(io->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1,
                                      &format, sizeof(format));
    }
    if (status == noErr) {
        AURenderCallbackStruct input = { Capture, io };
        status = AudioUnitSetProperty(io->unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 1,
                                      &input, sizeof(input));
    }
    return status;
}

static AudioObjectPropertyAddress GlobalProperty(AudioObjectPropertySelector selector) {
    return (AudioObjectPropertyAddress){ selector, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
}

static AudioObjectID DefaultDevice(AudioObjectPropertySelector selector) {
    AudioObjectPropertyAddress address = GlobalProperty(selector);
    AudioObjectID device = kAudioObjectUnknown;
    UInt32 size = sizeof(device);
    AudioObjectGetPropertyData(kAudioObjectSystemObject, &address, 0, NULL, &size, &device);
    return device;
}

typedef struct {
    AudioObjectID device;
    AudioObjectPropertyAddress address;
} RouteProperty;

@implementation FabricSystemCallAudioDevice {
    id<RTC_OBJC_TYPE(RTCAudioDeviceDelegate)> _delegate;
    CallAudioIO _io;
    BOOL _duplex;
    BOOL _playing;
    BOOL _recording;
    BOOL _playoutInitialized;
    BOOL _recordingInitialized;
    dispatch_queue_t _routeQueue;
    AudioObjectPropertyListenerBlock _routeListener;
    dispatch_block_t _cancelRouteDelivery;
    NSObject *_routeObservation;
    RouteProperty _routeProperties[8];
    size_t _routePropertyCount;
}

// The WebRTC audio worker owns all state except the two Core Audio callbacks and the route listener.
- (double)deviceInputSampleRate { return FabricCallAudioFormat().mSampleRate; }
- (double)deviceOutputSampleRate { return FabricCallAudioFormat().mSampleRate; }
- (NSInteger)inputNumberOfChannels { return 1; }
- (NSInteger)outputNumberOfChannels { return 1; }
- (NSTimeInterval)inputIOBufferDuration { return 0.01; }
- (NSTimeInterval)outputIOBufferDuration { return 0.01; }
- (NSTimeInterval)inputLatency { return [self unitLatency]; }
- (NSTimeInterval)outputLatency { return [self unitLatency]; }

- (NSTimeInterval)unitLatency {
    Float64 seconds = 0;
    UInt32 size = sizeof(seconds);
    if (_io.unit) {
        AudioUnitGetProperty(_io.unit, kAudioUnitProperty_Latency, kAudioUnitScope_Global, 0, &seconds, &size);
    }
    return seconds;
}

- (BOOL)isInitialized { return _delegate != nil; }
- (BOOL)isPlayoutInitialized { return _playoutInitialized; }
- (BOOL)isRecordingInitialized { return _recordingInitialized; }
- (BOOL)isPlaying { return _playing; }
- (BOOL)isRecording { return _recording; }

- (BOOL)initializeWithDelegate:(id<RTC_OBJC_TYPE(RTCAudioDeviceDelegate)>)delegate {
    _delegate = delegate;
    _routeQueue = dispatch_queue_create("app.fabric.call-audio.route", DISPATCH_QUEUE_SERIAL);
    _io.playout = delegate.getPlayoutData;
    _io.recording = delegate.deliverRecordedData;
    return YES;
}

- (BOOL)terminateDevice {
    [self stopObservingRoute];
    [self disposeUnit];
    _io.playout = nil;
    _io.recording = nil;
    _delegate = nil;
    _playing = _recording = _playoutInitialized = _recordingInitialized = NO;
    return YES;
}

- (BOOL)initializePlayout { _playoutInitialized = YES; return YES; }
- (BOOL)initializeRecording { _recordingInitialized = YES; return YES; }

- (BOOL)startPlayout {
    _playing = YES;
    [self updateUnit];
    return YES;
}

- (BOOL)stopPlayout {
    _playing = _playoutInitialized = NO;
    [self updateUnit];
    return YES;
}

- (BOOL)startRecording {
    _recording = YES;
    [self updateUnit];
    return YES;
}

- (BOOL)stopRecording {
    _recording = _recordingInitialized = NO;
    [self updateUnit];
    return YES;
}

- (void)updateUnit {
    atomic_store_explicit(&_io.playing, _playing, memory_order_relaxed);
    if (!_playing && !_recording) {
        [self stopObservingRoute];
        [self disposeUnit];
    } else if (!_io.unit || _duplex != _recording) {
        [self rebuildForRoute];
    }
}

- (void)disposeUnit {
    if (_io.unit) {
        AudioOutputUnitStop(_io.unit);
        AudioUnitUninitialize(_io.unit);
        AudioComponentInstanceDispose(_io.unit);
        _io.unit = NULL;
        // Stop and dispose join the previous I/O before WebRTC accepts callbacks from a new thread.
        [_delegate notifyAudioOutputInterrupted];
        if (_duplex) {
            [_delegate notifyAudioInputInterrupted];
        }
    }
    free(_io.input);
    _io.input = NULL;
    _io.inputCapacity = 0;
}

- (BOOL)openUnitWithCapture:(BOOL)duplex {
    _duplex = duplex;
    OSStatus status = ConfigureUnit(&_io, duplex);
    if (status == noErr) {
        status = AudioUnitInitialize(_io.unit);
    }
    if (status == noErr && duplex) {
        UInt32 size = sizeof(_io.inputCapacity);
        status = AudioUnitGetProperty(_io.unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0,
                                      &_io.inputCapacity, &size);
        if (status == noErr) {
            _io.input = calloc(_io.inputCapacity, sizeof(int16_t));
            if (!_io.input || !_io.inputCapacity) {
                status = kAudioUnitErr_FailedInitialization;
            }
        }
    }
    if (status == noErr) {
        [_delegate notifyAudioOutputParametersChange];
        if (duplex) {
            [_delegate notifyAudioInputParametersChange];
        }
        status = AudioOutputUnitStart(_io.unit);
    }
    if (status != noErr) {
        os_log_error(OS_LOG_DEFAULT, "Call audio unit failed (duplex=%{public}d, status=%{public}d)", duplex, status);
        [self disposeUnit];
    }
    return status == noErr;
}

- (void)rebuildForRoute {
    [self stopObservingRoute];
    [self disposeUnit];
    [self observeRoute];
    if (_recording) {
        if ([self openUnitWithCapture:YES] || !_playing) {
            return;
        }
    }
    // A missing input must not stop the speaker. Keep the recording request so a later route change restores it.
    [self openUnitWithCapture:NO];
}

- (void)observeRoute {
    dispatch_queue_t queue = _routeQueue;
    NSObject *observation = [NSObject new];
    _routeObservation = observation;
    __weak FabricSystemCallAudioDevice *weakSelf = self;
    id<RTC_OBJC_TYPE(RTCAudioDeviceDelegate)> delegate = _delegate;
    // Only accessed on the serial route queue. A delegate retains a raw pointer to its WebRTC thread;
    // terminateDevice must prevent even an already queued HAL callback from posting to that thread.
    __block BOOL active = YES;
    __block BOOL scheduled = NO;
    _cancelRouteDelivery = ^{ active = NO; };
    _routeListener = ^(UInt32 count, const AudioObjectPropertyAddress *addresses) {
        if (!active || scheduled) {
            return;
        }
        scheduled = YES;
        // A Bluetooth/profile switch often sends several hardware notifications for the same change.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), queue, ^{
            scheduled = NO;
            if (!active) {
                return;
            }
            [delegate dispatchAsync:^{
                FabricSystemCallAudioDevice *device = weakSelf;
                if (device && device->_routeObservation == observation) {
                    [device rebuildForRoute];
                }
            }];
        });
    };

    [self observe:kAudioHardwarePropertyDefaultOutputDevice on:kAudioObjectSystemObject scope:kAudioObjectPropertyScopeGlobal];
    AudioObjectID output = DefaultDevice(kAudioHardwarePropertyDefaultOutputDevice);
    [self observe:kAudioDevicePropertyNominalSampleRate on:output scope:kAudioObjectPropertyScopeGlobal];
    [self observe:kAudioDevicePropertyStreamConfiguration on:output scope:kAudioDevicePropertyScopeOutput];
    if (_recording) {
        [self observe:kAudioHardwarePropertyDefaultInputDevice on:kAudioObjectSystemObject scope:kAudioObjectPropertyScopeGlobal];
        AudioObjectID input = DefaultDevice(kAudioHardwarePropertyDefaultInputDevice);
        if (input != output) {
            [self observe:kAudioDevicePropertyNominalSampleRate on:input scope:kAudioObjectPropertyScopeGlobal];
        }
        [self observe:kAudioDevicePropertyStreamConfiguration on:input scope:kAudioDevicePropertyScopeInput];
    }
}

- (void)observe:(AudioObjectPropertySelector)selector on:(AudioObjectID)device scope:(AudioObjectPropertyScope)scope {
    AudioObjectPropertyAddress address = { selector, scope, kAudioObjectPropertyElementMain };
    if (device != kAudioObjectUnknown &&
        AudioObjectAddPropertyListenerBlock(device, &address, _routeQueue, _routeListener) == noErr) {
        _routeProperties[_routePropertyCount++] = (RouteProperty){ device, address };
    }
}

- (void)stopObservingRoute {
    _routeObservation = nil;
    if (_cancelRouteDelivery) {
        dispatch_sync(_routeQueue, _cancelRouteDelivery);
        _cancelRouteDelivery = nil;
    }
    while (_routePropertyCount > 0) {
        RouteProperty property = _routeProperties[--_routePropertyCount];
        AudioObjectRemovePropertyListenerBlock(property.device, &property.address, _routeQueue, _routeListener);
    }
    _routeListener = nil;
}

@end
