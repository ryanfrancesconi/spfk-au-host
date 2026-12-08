// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

#import "HostTransportChannel.h"

#include <mach/mach_time.h>
#include <stdatomic.h>

// Objective-C for the blocks AUAudioUnit takes, with bodies that are plain C: struct copies, atomic
// loads and exchanges, and HostTransportC.h's inline arithmetic. No message is sent and no object is
// retained on the render thread.
//
// Triple buffer: the publisher owns one slot, the render thread one, and the third is exchanged
// between them. `shared` holds the exchanged slot's index, with `freshBit` set by a publish the
// render thread has not taken yet. Each side writes only the slot it owns, so neither side ever
// waits, a read is never torn, and a burst of publishes between two renders leaves the render
// thread the newest. A lock would make the render thread wait on the publisher. A pointer swap
// would leave the render thread holding replaced snapshots to retire or free.
static const uint32_t freshBit = 4;
static const uint32_t indexMask = 3;

@implementation HostTransportChannel {
    HostTransportSnapshotC _slots[3];
    _Atomic(uint32_t) _shared;
    uint32_t _publishSlot;
    uint32_t _renderSlot;

    // Render thread only.
    HostTransportRenderStateC _state;
    double _secondsPerHostTick;
}

- (instancetype)init {
    if ((self = [super init])) {
        _publishSlot = 0;
        atomic_init(&_shared, 1);
        _renderSlot = 2;

        mach_timebase_info_data_t timebase;
        mach_timebase_info(&timebase);
        _secondsPerHostTick = (double)timebase.numer / (double)timebase.denom * 1e-9;
    }
    return self;
}

- (void)publish:(const HostTransportSnapshotC *)snapshot {
    _slots[_publishSlot] = *snapshot;
    // Release: the slot's contents are visible before its index is. Acquire: the slot handed back
    // is one the render thread has finished reading.
    uint32_t previous = atomic_exchange_explicit(&_shared, _publishSlot | freshBit, memory_order_acq_rel);
    _publishSlot = previous & indexMask;
}

// MARK: - Render thread

// A C function rather than a method, so the observer calls it without a message send. It adopts a
// new snapshot only here, at the start of a render, so the AU's block calls within one render all
// see the same snapshot.
static void beginCycle(HostTransportChannel *channel, const AudioTimeStamp *timestamp) {
    if (!(timestamp->mFlags & kAudioTimeStampSampleTimeValid)) return;

    if (atomic_load_explicit(&channel->_shared, memory_order_acquire) & freshBit) {
        uint32_t previous = atomic_exchange_explicit(&channel->_shared, channel->_renderSlot, memory_order_acq_rel);
        channel->_renderSlot = previous & indexMask;

        bool hostTimeValid = timestamp->mFlags & kAudioTimeStampHostTimeValid;
        hostTransportAdopt(&channel->_state, &channel->_slots[channel->_renderSlot], timestamp->mSampleTime,
                           hostTimeValid ? timestamp->mHostTime : 0, hostTimeValid ? channel->_secondsPerHostTick : 0);
    }

    hostTransportBeginCycle(&channel->_state, (int64_t)timestamp->mSampleTime);
}

// Each block captures the channel strongly; that is what keeps it alive. Calling a block retains
// nothing, and the AU releases its blocks when it drops or replaces them, which is never on the
// render thread, so the channel is never freed there. `channel->_state` is a direct ivar access,
// not a message.
- (AURenderObserver)makeRenderObserver {
    HostTransportChannel *channel = self;

    return ^(AudioUnitRenderActionFlags actionFlags, const AudioTimeStamp *timestamp, AUAudioFrameCount frameCount,
             NSInteger outputBusNumber) {
        if (actionFlags & kAudioUnitRenderAction_PreRender) beginCycle(channel, timestamp);
    };
}

- (AUHostMusicalContextBlock)makeMusicalContextBlock {
    HostTransportChannel *channel = self;

    return ^BOOL(double *currentTempo, double *timeSignatureNumerator, NSInteger *timeSignatureDenominator,
                 double *currentBeatPosition, NSInteger *sampleOffsetToNextBeat,
                 double *currentMeasureDownbeatPosition) {
        if (!channel->_state.hasSnapshot) return NO;

        HostMusicalValuesC values = hostTransportCurrentValues(&channel->_state);
        if (currentTempo) *currentTempo = values.tempo;
        if (timeSignatureNumerator) *timeSignatureNumerator = values.timeSignatureNumerator;
        if (timeSignatureDenominator) *timeSignatureDenominator = (NSInteger)values.timeSignatureDenominator;
        if (currentBeatPosition) *currentBeatPosition = values.beatPosition;
        if (sampleOffsetToNextBeat) *sampleOffsetToNextBeat = (NSInteger)values.sampleOffsetToNextBeat;
        if (currentMeasureDownbeatPosition) *currentMeasureDownbeatPosition = values.measureDownbeatPosition;
        return YES;
    };
}

- (AUHostTransportStateBlock)makeTransportStateBlock {
    HostTransportChannel *channel = self;

    return ^BOOL(AUHostTransportStateFlags *transportStateFlags, double *currentSamplePosition,
                 double *cycleStartBeatPosition, double *cycleEndBeatPosition) {
        if (!channel->_state.hasSnapshot) return NO;

        HostMusicalValuesC values = hostTransportCurrentValues(&channel->_state);
        if (transportStateFlags) {
            AUHostTransportStateFlags flags = 0;
            if (values.changed) flags |= AUHostTransportStateChanged;
            if (values.moving) flags |= AUHostTransportStateMoving;
            if (values.cycling) flags |= AUHostTransportStateCycling;
            *transportStateFlags = flags;
        }
        if (currentSamplePosition) *currentSamplePosition = values.samplePosition;
        if (cycleStartBeatPosition) *cycleStartBeatPosition = values.cycleStartBeat;
        if (cycleEndBeatPosition) *cycleEndBeatPosition = values.cycleEndBeat;
        return YES;
    };
}

@end
