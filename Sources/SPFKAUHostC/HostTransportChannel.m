// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

#import "HostTransportChannel.h"

#include <mach/mach_time.h>
#include <stdatomic.h>

// Triple buffer: the publisher owns one slot, the render thread one, and the third is exchanged
// between them. `shared` holds the exchanged slot's index, with `freshBit` set by a publish the
// render thread has not taken yet.
static const uint32_t freshBit = 4;
static const uint32_t indexMask = 3;

@implementation HostTransportChannel {
    HostTransportSnapshotC _slots[3];
    _Atomic(uint32_t) _shared;
    uint32_t _publishSlot;
    uint32_t _renderSlot;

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
    uint32_t previous = atomic_exchange_explicit(&_shared, _publishSlot | freshBit, memory_order_acq_rel);
    _publishSlot = previous & indexMask;
}

// MARK: - Render thread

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
