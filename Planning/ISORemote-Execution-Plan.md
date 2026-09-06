# ISORemote Execution Plan

ISORemote will be a native cross-platform SwiftUI app for iPhone, iPad, and Mac. It will discover running ISORecorder instances with Bonjour, use `NWProtocolWebSocket` for operational state and control, preserve the existing plain HTTP automation interface, and use NDI for video previews.

All video preview transport will use NDI:

- ISORemote connects directly to existing NDI sources using NDI's lowest-bandwidth receiver mode.
- ISORecorder publishes low-resolution, low-frame-rate NDI proxy sources for AVFoundation and other non-NDI video inputs.
- WebSocket carries operational state, controls, audio meters, logs, and process telemetry.

## Decisions

- Remote scope is limited to the recording dashboard and operational controls. Configuration remains in ISORecorder.
- ISORemote targets iOS/iPadOS 26 and macOS 26.
- The Mac app is native SwiftUI, not Mac Catalyst.
- The initial protocol is open on the trusted local network. Authentication and pairing are deferred.
- Multiple ISORecorder instances may be present and selectable.
- Non-NDI proxy previews default to a maximum of 640x360 at approximately 2 fps, with the values centralized and easy to change in code.
- ISORemote disconnects and releases NDI resources while backgrounded.
- The existing plain HTTP automation routes remain supported.
- The project remains hand-maintained; do not introduce XcodeGen.
- The iOS app is intended for App Store distribution. Both Mac apps continue to use Developer ID distribution.
- Changes to `/Users/davbeck/Developer/swift-ndi` must be made on a branch and merged through a pull request.

## Architecture

| Concern | Transport or owner |
| --- | --- |
| Recorder discovery | Bonjour service advertised by ISORecorder and browsed with `NWBrowser` |
| Dashboard state and commands | Versioned JSON over `NWProtocolWebSocket` |
| Existing automation API | Plain HTTP on port 8765, preserving current routes and responses |
| Original NDI previews | ISORemote connects directly using NDI's lowest-bandwidth mode |
| Camera and other video previews | ISORecorder advertises low-resolution, 2 fps NDI proxy sources |
| Audio meters | ISORecorder calculates levels and sends compact updates over WebSocket |
| Logs | WebSocket subscription with bounded history followed by live entries |
| CPU and memory | Sampled from the ISORecorder process while a log screen is open |

The HTTP and WebSocket servers should be integrated as one logical `RemoteControlService`, sharing command handling, state production, lifecycle, and diagnostics. Keep HTTP on port 8765 and use a separate WebSocket listener advertised through Bonjour. Serving both on one socket while specifically using `NWProtocolWebSocket` would require unnecessary HTTP-upgrade multiplexing or a custom parser; separate listeners preserve the automation contract while sharing everything above the transport layer.

## Target and Module Structure

Manually add a multiplatform `ISORemote` application target to the existing Xcode project with:

- iOS/iPadOS 26 and macOS 26 deployment targets.
- Native SwiftUI on every platform.
- Mac Catalyst disabled.
- Platform-appropriate signing:
  - iOS: App Store distribution.
  - macOS: Developer ID.
- No background modes.
- A local-network usage description and ISORecorder Bonjour service declaration.
- A shared `ISORemote` scheme plus iOS and macOS archive configurations.
- New app assets, icons, entitlements, and privacy metadata.

Extend `Packages/ISORecorderShared/Package.swift` with narrowly separated products:

### `ISORecorderProtocol`

- Foundation-only wire models, identifiers, commands, events, protocol versioning, and Codable tests.
- Supports iOS 26 and macOS 15 or later so the existing ISORecorder deployment target does not need to change.

### `ISORemoteFeature`

- Cross-platform connection model, discovery, NDI preview coordination, and adaptive SwiftUI views.
- Depends on `ISORecorderProtocol`, `Network`, and `NDI`.

### `ISORecorderShared`

- Remains the macOS recording implementation.
- Depends on `ISORecorderProtocol` and gains the server-side adapter.

This avoids making the existing AppKit-oriented views and recording types compile for iOS.

## Phase 0: Integration and Distribution Spikes

Before building the main feature, prove the external boundaries with small disposable test harnesses:

1. Establish an `NWProtocolWebSocket` listener and client on macOS/iOS 26, including JSON messages, ping/pong, close handling, and reconnection.
2. Confirm HTTP remains available unchanged on port 8765 while the WebSocket listener runs concurrently.
3. Link the NDI iOS static library into a minimal iOS 26 app, archive it, and run App Store validation.
4. Test NDI discovery and lowest-bandwidth reception on a physical iPhone or iPad.
5. Create a minimal NDI sender and verify that `NDIlib_send_get_no_connections` changes when a receiver connects and disconnects.
6. Check the current NDI SDK license and required notices before deciding how its static library is made available to local builds and CI. Do not commit redistributable SDK binaries until that is confirmed.

Exit criterion: a physical iOS device discovers both ISORecorder's Bonjour service and an NDI source, displays a low-bandwidth frame, and the archive reaches App Store validation without linkage errors.

## Phase 1: `swift-ndi` Pull Request

All dependency changes happen in `/Users/davbeck/Developer/swift-ndi` on a branch and enter `main` only through a reviewed pull request.

### Receiver Configuration

Add a public configuration type such as:

```swift
public struct NDIReceiverConfiguration: Hashable, Sendable {
	public var bandwidth: Bandwidth
	public var capturedMedia: Set<Media>
}
```

Support at least:

- `.highest`
- `.lowest`
- `.audioOnly`

Thread the configuration through `NDIReceiver`, `NDIPlayer`, and player pooling. The pool key must include source name and receiver configuration so a lowest-bandwidth remote player cannot accidentally reuse a highest-bandwidth player.

ISORemote requests `.lowest` and video frames. ISORecorder's recording path retains `.highest`.

### Sender Support

Extend the injected `NDI` dependency client with the SDK send operations:

- Create and destroy sender.
- Synchronous or safely owned asynchronous video send.
- `NDIlib_send_get_no_connections`.
- Source-name lookup where useful.

Add an `NDISender` actor or equivalent that:

- Owns the SDK handle.
- Advertises a stable source name.
- Accepts video frames without exposing unsafe C lifetime requirements.
- Reports the current receiver count.
- Provides an asynchronous connection-count stream so consumers react to zero/nonzero transitions without implementing their own polling.
- Performs blocking SDK waits on a dedicated thread or queue, not the cooperative Swift executor or main actor.
- Stops its observer and flushes outstanding frames during teardown.

Prefer synchronous sends on the sender's dedicated execution context for the initial 2 fps implementation unless measurements show excessive blocking. This provides simpler buffer ownership than `NDIlib_send_send_video_async_v2`.

### Dependency Tests

Add tests for:

- Correct bandwidth in the receiver descriptor.
- Distinct player pooling for different configurations.
- Sender creation and destruction exactly once.
- Safe video-buffer lifetime.
- Connection-count transitions and cancellation.
- No frame work when the connection count is zero.
- Failure behavior when the NDI runtime cannot load.
- iOS 26 and macOS 26 builds.

After the pull request merges, update ISORecorder's pinned `swift-ndi` revision. A temporary local path dependency can be used during development but should not be committed.

## Phase 2: Versioned Remote Protocol

Create a version-one wire protocol using JSON WebSocket text messages. Media stays outside this protocol.

Every envelope should include:

- Protocol version.
- Message kind.
- Request or event identifier.
- Optional command request ID.
- Recorder state revision.
- Payload.

The initial handshake exchanges:

- Supported protocol-version range.
- Stable recorder instance UUID.
- Recorder display name.
- ISORecorder app and build version.
- ISORemote client identity and version.

The server then sends a complete authoritative snapshot. Subsequent events are revisioned incremental updates. If ISORemote sees a revision gap, it requests a new snapshot instead of attempting to reconstruct missing state.

### Snapshot Content

Recorder-level state:

- Idle, starting, recording, or stopping.
- Current section name.
- Recording directory display path.
- Fallback-directory warning.
- Available and total disk capacity.
- ProPresenter endpoint and connection state.
- Source ordering.

Per-source state:

- Stable `Source.ID`.
- Display name.
- Audio and video capabilities and availability.
- Recording duration.
- Serializable equivalent of `SourceRecordingStatus`.
- Track health and interruption/drop warnings.
- Preview descriptor:
  - `.directNDI(name:)`
  - `.proxyNDI(name:)`
  - `.none`
- Last-known video aspect ratio.
- Current audio levels and peak levels.

Commands:

- `setRecordingActive(Bool)` rather than toggle, so retries remain idempotent.
- `setSectionName(String)`.
- `chop`.
- `subscribeLogs`.
- `unsubscribeLogs`.
- `requestSnapshot`.

Every command gets a correlated success or error response. Start and stop acknowledge only after the existing recording transition completes.

## Phase 3: Unified Recorder-Side Remote Service

Replace `RemoteControlServer.swift` with a layered service:

### `RemoteControlService`

- Starts and stops all transports and Bonjour advertisement.
- Owns connected-client sessions.

### `RecorderCommandGateway`

- Calls `RecordingManager` on the main actor.
- Is shared by HTTP and WebSocket handlers.

### `RecorderStatePublisher`

- Observes manager state and each `StreamSession.infoPublisher`.
- Creates snapshots and revisioned events.

### `HTTPAutomationServer`

- Preserves port 8765 and the exact existing routes:
  - `GET /recording/status`
  - `PUT /recording/start`
  - `PUT /recording/stop`
- Preserves response fields and status codes with regression tests.

### `WebSocketServer`

- Uses `NWProtocolWebSocket`.
- Handles handshake, commands, event broadcast, ping/pong, and closure.

### `RecorderBonjourAdvertiser`

- Advertises `_isorecorder._tcp`.
- Publishes recorder UUID, protocol range, WebSocket port, HTTP port, and app version as TXT metadata.

Bonjour should advertise identity and capabilities, not rapidly changing recording state.

The service remains unauthenticated. Bind it to local-network interfaces, do not add incomplete PIN scaffolding, and document that it is intended for trusted LANs.

## Phase 4: Audio, Storage, and Operational State

Move presentation-neutral calculations out of the current views:

- Extract disk sampling from `AvailableSpaceView` into a testable service shared by the local view and remote state publisher.
- Give each source a server-side audio-meter producer based on the existing `FrameSourceAudioMeter`.
- Publish one batched meter event containing all changed sources at roughly 10 Hz.
- Coalesce or drop stale meter events per client; never let a slow remote build an unbounded queue.
- Stop audio-meter subscriptions when no WebSocket clients need dashboard updates.
- Move source recording-status derivation into a platform-neutral value so the local and remote dashboards cannot disagree.

## Phase 5: Demand-Driven NDI Proxy Previews

For each non-NDI video source, create a `RemotePreviewPublisher`:

1. Create an `NDISender` immediately so the preview source remains discoverable.
2. Use a stable source name incorporating the recorder instance and source UUID, not only the mutable display name.
3. Observe the sender's connection-count stream.
4. At zero receivers:
   - Do not subscribe to the capture source.
   - Do not allocate scaling buffers.
   - Do not convert or send frames.
5. On the first receiver:
   - Subscribe using the existing low-latency one-frame buffering path.
   - Take at most one frame every 500 ms.
   - Downscale into a reusable `CVPixelBufferPool`, fitting within 640x360 while preserving aspect ratio.
   - Convert to the selected NDI-compatible pixel format.
   - Send on the NDI sender's execution context.
6. When the count returns to zero:
   - Cancel the frame subscription.
   - Flush the sender.
   - Release transient buffers while leaving the sender advertised.

Keep preview constants together:

```swift
struct RemotePreviewConfiguration {
	var maximumDimensions = CGSize(width: 640, height: 360)
	var framesPerSecond = 2.0
	var pixelFormat = ...
}
```

Do not expose them as user settings initially.

NDI sources are not republished. Their WebSocket descriptor carries the original NDI source name, and ISORemote creates a lowest-bandwidth `NDIPlayer`.

Acceptance criteria:

- Zero proxy conversion work with zero receivers.
- Conversion begins shortly after the first receiver connects.
- Conversion stops shortly after the last receiver disconnects.
- Multiple remote devices share the same sender correctly.
- Starting or stopping a preview never changes the recording subscriber or writer.
- A recording soak shows no new capture or writer drops while previews are active.

## Phase 6: ISORemote Connection Model and UI

### Shared Behavior

`RemoteRecorderModel` owns:

- Bonjour browser results.
- Selected recorder.
- Last-selected recorder persistence.
- WebSocket connection and reconnect policy.
- Authoritative snapshot.
- In-flight commands.
- Per-source NDI players.
- Foreground lifecycle.

When backgrounded:

- Close WebSocket cleanly.
- Cancel reconnect attempts.
- Release NDI players.
- Retain only the selected recorder identity.
- Rediscover and reconnect on foreground entry.

Disconnected snapshots may remain visible but must be clearly stale; all commands are disabled.

### iPhone

- Use `NavigationStack`.
- Show the recorder browser as the root when no recorder is selected.
- Use a single-column dashboard.
- Present logs as a pushed destination.
- Put Record and Chop controls in the toolbar or a compact operational header.
- Provide an obvious path back to recorder selection.

### iPad

- Use `NavigationSplitView`.
- Put discovered recorders in the sidebar.
- Use a responsive multi-column source dashboard in the detail.
- Present logs as a detail destination or sheet based on size class.
- Preserve selection through rotation and multitasking resizing.

### macOS

- Use a resizable `WindowGroup`, not a mobile navigation shell.
- Use a source-list sidebar for discovered recorders.
- Put the dashboard in the main content area.
- Use a standard toolbar that duplicates frequent Start/Stop and Chop commands.
- Add menu commands for Start/Stop, Chop, Rename Section, Reconnect, and Show Logs, with correct enablement and discoverable shortcuts.
- Put logs in a separate normal window.
- Restore window size, sidebar visibility, and selected recorder.
- Respect system appearance rather than forcing dark mode.
- Support keyboard navigation, tooltips, focus rings, and VoiceOver labels.

The source dashboard can remain tile-based because each item is media-oriented, but it should use adaptive native spacing and density instead of reproducing the fixed macOS-only implementation.

## Phase 7: Logs and ISORecorder Process Metrics

Refactor `LogHandler.swift` around a `LogStore` or `LogEventHub` while preserving the existing hidden daily file unchanged.

The hub should:

- Assign monotonically increasing sequence numbers.
- Broadcast structured timestamp, level, and message entries.
- Maintain bounded recent history.
- On subscription, return entries from the last five minutes, capped at 500 entries.
- If the app has restarted and memory lacks that history, tail and parse the current daily file.
- Register the live subscription atomically with the history cursor so entries cannot fall into a history/live gap.
- Do no remote-log work until at least one client requests logs.

Add a `ProcessMetricsSampler` that reports the ISORecorder process:

- Physical memory footprint in bytes.
- CPU percentage calculated from process CPU-time delta over wall-clock delta.
- Activity Monitor-style CPU semantics, allowing more than 100% for multicore use.
- One sample per second only while a local or remote log screen is open.

Both log screens show:

- Current CPU and memory in a compact header.
- Search field.
- Level filter.
- Timestamp, level, and message rows.
- Follow-live toggle.
- Copy selected and copy all visible.
- Export or save on macOS; share sheet on iOS.
- Connected or disconnected indication in ISORemote.

ISORecorder gains:

- A Logs window.
- A standard menu command to open it.
- A Menu Bar Extra item for quick access.

The log file must remain `<recording root>/YYYY-MM-DD/.ISORecorder.log`, continue switching with the resolved recording destination, and retain the existing `xctest` isolation.

## Phase 8: Testing and Reliability Verification

### Unit Tests

- Protocol encoding, decoding, and incompatible-version behavior.
- Snapshot revision-gap recovery.
- Command IDs, acknowledgements, and idempotent start/stop.
- Exact legacy HTTP routes and response shapes.
- Bonjour result deduplication and removal.
- Multiple-recorder selection and last-selection restoration.
- Reconnect backoff using injected clocks.
- Slow-client event coalescing and bounded queues.
- Meter batching and stale-level behavior.
- Log history cutoff, 500-entry cap, rotation, and history/live handoff.
- Process metrics parsing and CPU-delta calculation.
- Foreground/background teardown.
- Cross-platform view-model behavior.

### UI and Snapshot Tests

- iPhone portrait and landscape.
- iPad compact split view and full-screen layouts.
- macOS narrow, default, and wide windows.
- No recorders, discovering, connecting, connected, recording, stopping, stale, and error states.
- Light mode, dark mode, increased contrast, reduced motion, and representative long source names.
- VoiceOver labels and keyboard-only Mac operation.

### Integration Tests

Run ISORecorder and ISORemote on loopback or an injected transport to verify:

- WebSocket snapshot and commands.
- HTTP automation and WebSocket control operating concurrently.
- Two simultaneous ISORemote clients.
- Log subscriptions beginning and ending independently.
- Client disconnection during start or stop.
- Recorder relaunch with the same persisted Bonjour identity.

### Physical-Network Verification

Use a Mac recorder plus iPhone, iPad, and Mac remotes:

- Multiple ISORecorder instances appear distinctly.
- Last-selected reconnection works.
- Original NDI previews use lowest bandwidth.
- USB and camera proxy NDI sources start work only after receiver connection.
- Audio meters remain responsive.
- Logs contain the expected recent history and continue live.
- CPU and memory values match an external measurement closely enough to validate their semantics.
- Backgrounding releases connections and foregrounding restores them.
- Existing port-8765 automations remain unchanged.

Finish with a sustained recording soak with previews both disconnected and active. Measure CPU, memory, network use, source gaps, writer health, and final media validity. Run media validation after recording rather than concurrent full-frame scans that could distort the measurement.

## Suggested Pull Request Sequence

1. `swift-ndi`: configurable receiver bandwidth and sender/connection-count APIs.
2. ISORecorder: protocol module, unified remote service, Bonjour, and preserved HTTP API.
3. ISORecorder: ISORemote target, discovery, connection model, and operational UI without previews.
4. ISORecorder: audio meters and NDI preview publishing and receiving.
5. ISORecorder: log viewers and process telemetry.
6. ISORecorder: platform polish, integration tests, App Store packaging, and reliability soak.

Each pull request should leave the workspace buildable and independently testable. Run the full ISORecorder workspace suite after every cross-cutting package or recording-path change.

## Definition of Done

- ISORemote builds and runs natively on iOS/iPadOS 26 and macOS 26.
- The iOS archive passes App Store validation; both Mac apps archive with Developer ID.
- Multiple ISORecorder instances are discoverable and selectable.
- Dashboard information and operational controls stay synchronized.
- HTTP automations on port 8765 remain compatible.
- WebSocket state and control use `NWProtocolWebSocket`.
- NDI sources use direct lowest-bandwidth preview.
- Other video sources publish 640x360, 2 fps proxy NDI only while receivers are connected.
- Audio meters require no remote audio stream.
- Both apps offer log viewing with bounded history, live follow, and ISORecorder CPU and memory.
- Backgrounding ISORemote releases all network and NDI resources.
- Remote use produces no demonstrated recording-reliability regression.
