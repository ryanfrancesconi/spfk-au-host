// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

#pragma once

#import <AudioToolbox/AudioToolbox.h>
#import <Foundation/Foundation.h>

#include "HostTransportC.h"

NS_ASSUME_NONNULL_BEGIN

/// One Audio Unit's line to the host transport: the latest published snapshot, and the blocks
/// that report it at the sample time of the render they are called in.
///
/// The host blocks receive no timestamp, so each unit gets a pre-render observer that records its
/// cycle's sample time for that unit's own blocks to read. Keeping this per unit means the result
/// never depends on the order the engine renders other nodes in. Out-of-process units call the
/// blocks within the same render cycle, after that observer.
///
/// `publish:` is for one thread at a time (HostAUState serializes it under its lock). The observer
/// and blocks run on the render thread, never wait on the publisher, and neither allocate nor
/// free. The blocks keep the channel alive, so its lifetime is the unit's hold on them.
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
