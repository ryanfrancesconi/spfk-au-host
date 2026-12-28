# SPFKAUHost

[![Version](https://img.shields.io/github/v/tag/ryanfrancesconi/spfk-au-host)](https://github.com/ryanfrancesconi/spfk-au-host/tags)
[![Swift](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fryanfrancesconi%2Fspfk-au-host%2Fbadge%3Ftype%3Dswift-versions)](https://swiftpackageindex.com/ryanfrancesconi/spfk-au-host) [![Platforms](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fryanfrancesconi%2Fspfk-au-host%2Fbadge%3Ftype%3Dplatforms)](https://swiftpackageindex.com/ryanfrancesconi/spfk-au-host)

Audio Unit hosting for `AVAudioEngine`: finding the units installed on the system, validating them,
and running a chain of them as inserts in a signal path.

## Features

- Scan and validate installed components, with the results cached as JSON. Later launches validate
  only what was added or updated since the cache was written.
- Pick up plugins installed or removed while the app runs
- Validate with `auval` on macOS, for units the system does not pass or for every unit
- `AudioUnitManager` loads that cache, keeps the list of available units current as it changes, and
  passes its events on once the list is up to date
- An `AudioUnitChain` actor with a fixed number of insert slots between an input and an output node.
  Insert, bypass, swap and remove by slot index; the chain reconnects after each change.
- Snapshot and restore a chain with each unit's full state
- A slot whose unit fails to load keeps the unit's settings, to save or to try again
- Factory presets, user presets in `~/Library/Audio/Presets`, and `AudioUnitPresetStorage` for
  presets kept in the same folder layout
- `HostAUState` publishes the transport to hosted units, which compute tempo, beat position and
  transport state on the render thread at the sample time of each render. A chain given one
  attaches each unit as it inserts it, before allocating it, and detaches it on removal
- Group available components by manufacturer (`AudioUnitManufacturerCollection`)

## Usage

```swift
let cache = AudioUnitCacheManager(cachesDirectory: cachesURL, delegate: self)
do { try await cache.load() } catch { /* no cache yet */ }
try await cache.refreshCache()
```

The chain's delegate is an `AudioUnitChainDelegate`, which attaches and connects nodes in your
engine:

```swift
let chain = AudioUnitChain(delegate: host)
try await chain.updateIO(input: player, output: mixer)
try await chain.insertAudioUnit(componentDescription: delay, at: 0)
try await chain.bypassEffect(at: 0, isBypassed: true)
```

## Concurrency

Swift 6 language mode with strict concurrency checking. The cache manager and `AudioUnitChain` are
actors; their delegates are `Sendable` and receive `async` callbacks. `AudioUnitManager` is
`@MainActor`. Instantiation is raced
against a timeout, and `requestViewControllerUnlessInvalidated()` against a timeout and the unit's
invalidation, because Apple's calls never return when the hosting process dies. An instantiation
whose hosting process timed out or dropped its connection throws rather than retrying in process. A
restored unit's state is set on a thread of its own, raced against a timeout and the unit's
invalidation. Connections, allocation, reset and the state read by `snapshot()` are not bounded: a
hung hosting process holds the thread making them, so a host guards them with
`AudioUnitHostCheck`, which asks each out-of-process unit's host to answer first. A unit whose host
timed out is refused at once until a probe left waiting on it returns or the unit is invalidated.
The chain checks its own units that way before each change to its slots, and leaves units whose
host died out of the signal path. `validate(components:)` runs
in the caller's task, so cancelling the caller cancels the validations in flight. `createCache`
scans in a task of its own, ended by cancelling the caller, `cancelScan()` or `dispose()`.
`HostAUState` publishes a snapshot of the transport to each attached unit through a triple buffer:
neither the publisher nor the render thread waits, and the render side, written in C, neither
allocates nor frees.

## Notes

- The cache manager, `AudioUnitManager` and the chain hold their delegates weakly. Keep the delegate
  alive while any of them is in use.
- The chain never touches an engine directly. Its delegate does every attach and connect, and the
  chain detaches, allocates and resets its units through the delegate too, so every graph change
  runs where the delegate makes its connections.
- Inserts are stereo. A unit with a mono input is refused.
- `auval` validation and the user preset folders are macOS only.

## About

[Spongefork](https://spongefork.com) is a small software studio in Portland, Oregon. Founded in [1999](https://spongefork.com/history/) by musician and developer [Ryan Francesconi](https://ryanfrancesconi.com/), Spongefork began as a live audio improvisation instrument of the same name. From 2026, it returns as a home for media tools and experiments for anyone curating collections of sound, photos or video. Alongside the apps, Spongefork shares open source components on [GitHub](https://github.com/ryanfrancesconi).
