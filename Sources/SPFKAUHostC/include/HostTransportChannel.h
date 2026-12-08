// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

#pragma once

#import <AudioToolbox/AudioToolbox.h>
#import <Foundation/Foundation.h>

#include "HostTransportC.h"

NS_ASSUME_NONNULL_BEGIN

/// One Audio Unit's line to the host transport: the latest published snapshot, and the blocks
/// that report it at the sample time of the render they are called in.
///
/// Publishing and reading never wait on each other, and the render side neither allocates nor
/// frees. One publisher at a time. The blocks keep the channel alive.
NS_SWIFT_SENDABLE
@interface HostTransportChannel : NSObject

- (void)publish:(const HostTransportSnapshotC *)snapshot;

/// Adopts the newest snapshot and records the cycle's sample time; add it to the unit whose
/// blocks this channel answers.
- (AURenderObserver)makeRenderObserver;

/// Report "no context" until a snapshot has been published.
- (AUHostMusicalContextBlock)makeMusicalContextBlock;
- (AUHostTransportStateBlock)makeTransportStateBlock;

@end

NS_ASSUME_NONNULL_END
