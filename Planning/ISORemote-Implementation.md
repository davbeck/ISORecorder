# ISORemote implementation and verification

This work is delivered in one ISORecorder PR. The existing, merged `swift-ndi`
receiver/sender work is consumed at revision
`45dc540f7df3af829dc313073bc7dcbf20552d37`. Current dependency main
`c7a3de70c9a77782f8d58a5cba960bb1e5353271` fails to compile because
`NDIAudioFrame.description` references an unavailable `timecode` property.
No dependency checkout or SDK binary is modified or vendored here.

## Components

- `ISORecorderProtocol`: Foundation-only version-one JSON models, shared source
  recording-status derivation, incremental updates, revision recovery, and telemetry.
- `ISORecorderTransport`: `NWProtocolWebSocket` framing, ping/pong and close handling,
  message limits, and a bounded 64-message per-peer outbox. Pending meter changes
  merge by source; CPU samples coalesce; reliable overflow disconnects the peer.
- `ISORecorderLogUI`: the platform-adaptive log viewer shared by both apps, without
  pulling the remote connection feature into the recorder module.
- `ISORemoteFeature`: `NWBrowser` discovery, Bonjour SRV resolution to WebSocket
  URLs, persisted recorder selection, reconnect backoff, lifecycle teardown,
  lowest-bandwidth/video-only NDI players, adaptive dashboards, and log UI.
- `RemoteControlService`: shared command gateway, authoritative recorder state,
  HTTP automation, WebSocket sessions, Bonjour identity, meters, and log subscriptions.
- `RemotePreviewPublisher`: stable advertised proxy names, demand tracking,
  independent one-frame capture buffering, a reusable BGRA scaling pool, and
  synchronous NDI sends on a dedicated utility queue. Defaults are centralized at
  640×360 and 2 fps. The original recording subscriber and writer are independent.
- `LogStore` and `ProcessMetricsSampler`: atomic history/live registration,
  five-minute/500-entry history, bounded current-file tail recovery, live entries,
  physical footprint, and CPU time divided by elapsed wall time without a core-count
  normalization. A sampler exists only while a log screen subscribes.

Both apps use native SwiftUI scenes. ISORemote targets iOS/iPadOS 26 and macOS 26;
ISORecorder keeps its existing deployment target. The hand-maintained Xcode project
has a shared ISORemote scheme and platform-specific export options in `Distribution`.

## Network contract

Remote control must be enabled in ISORecorder before the service starts. It is
intended for a trusted LAN: there is no authentication or pairing. The WebSocket
listener accepts peers on the local link and advertises `_isorecorder._tcp`.
The stable recorder UUID is saved in UserDefaults. Bonjour TXT records contain
identity, protocol range, ports, and app version; recording state travels over
WebSocket instead of TXT records.

Existing HTTP automation remains on port 8765:

| Request | Response |
| --- | --- |
| `GET /recording/status` | 200: `success`, `isActive`, `sources` |
| `PUT /recording/start` | 200: `success: true`, `isActive: true` |
| `PUT /recording/stop` | 200: `success: true`, `isActive: false` |
| Any other route/method | 404: `success: false`, `error: "Not found"` |

WebSocket endpoints use `ws://<resolved-host>:<advertised-port>/`. Messages are JSON
text envelopes defined by `RemoteEnvelope`. The server requires a compatible hello
before commands, then sends an authoritative snapshot. Updates increment the state
revision; meters/logs/metrics do not. A client requests a snapshot after an update
gap. Command responses carry the original request ID. Start and stop await recording
transitions; the recorder retains a bounded result cache keyed by client/request ID.

The remote disconnects, stops discovery and reconnect attempts, clears transient
state, and releases preview players on background entry. A disconnected dashboard
is labeled as last known state, has no live meters/previews, and disables controls.

## Local verification

The final branch rebased onto `0286f12` passes 275 workspace tests (261 recorder
tests, 7 protocol/transport tests, and 7 remote feature/snapshot tests), including
the merged preview state-warning regression from PR #6. Dashboard fixtures use a
fixed window backing scale and pass normal comparison. The PR format check passes.
The signed development iOS archive and unsigned native Mac archive both pass
`bin/verify-remote-archive.swift`.

The following checks are part of this PR:

- Workspace builds for the recorder and native Mac remote.
- iOS device and x86_64 simulator builds, plus signed development and unsigned
  iOS archives with the installed NDI static library.
- Native Mac archive with its bundled NDI runtime, notices, and privacy metadata.
- Protocol round trips, incompatible versions, revision gaps and incremental removal.
- Bounded output, reliable overflow, and meter coalescing across multiple sources.
- Selection restoration, discovery deduplication/removal, correlated commands,
  injected-clock reconnect backoff, and background cancellation.
- Exact legacy HTTP response shapes and idempotent start/stop through the gateway.
- Real Bonjour discovery and WebSocket resolution, two concurrent direct clients,
  shared HTTP/WebSocket control, independent log subscriptions, and ping/pong.
- Proxy demand without disturbing a recording subscription, 640×360 conversion,
  cancellation back to one subscriber, and a missing NDI runtime.
- Log history/live handoff, bounded history, multiline file-tail parsing, and the
  existing log-destination/rotation and media-writing suites.
- Native dashboard component snapshots at 400, 860 and 1260-point content widths
  (corresponding to 640, 1100 and 1500-point windows with a 240-point sidebar), including
  light/dark appearance and a long source name.

Use the repository workspace commands from `AGENTS.md`. To run the remote suites:

```sh
xcodebuild test -workspace ISORecorder.xcworkspace -scheme ISORemote \
  -destination 'platform=macOS'
```

Install the NDI SDK for Apple at `/Library/NDI SDK for Apple/`. The app links
`lib/iOS/libndi_ios.a` for iOS devices. The installed archive also contains an
x86_64 iOS Simulator slice; it has no arm64 Simulator slice. The target excludes
arm64 only for Simulator builds, leaving iOS device and Mac architectures intact. On Mac, Xcode's standard
Embed Frameworks phase copies and signs the SDK runtime into the app bundle.
The SDK's third-party notices are included as an app resource, and the dashboard
and About metadata include the NDI attribution.

## Distribution and physical verification gates

The execution plan's release definition of done is **not yet verified**:

1. **Signing and App Store validation.** The local keychain has an Apple Development
   identity, with no Developer ID identity. Signed development and unsigned iOS archives complete. App Store export of the
   signed archive reports `No profiles for co.davidbeck.ISORemote were found`. Complete a signed
   archive with the intended distribution account, export it, and run App Store
   validation. No App Store upload or publication was attempted.
2. **Physical device support.** The DDI issue is resolved. Development-signed builds
   run on the attached iPhone 13 Pro and iPad Pro (12.9-inch, sixth generation), both
   on OS 27.0.1. Discovery, direct/proxy previews, controls, rotation, foreground
   restoration, and recorder restart recovery pass. See the
   [physical QA report](ISORemote-Hardware-QA-2026-11-05.md) for the tested matrix
   and limits. Installed simulator runtimes remain arm64-only while the NDI
   simulator library is x86_64-only.
3. **NDI distribution terms.** Review the installed NDI 6.3.2 license before release.
   Its Product definition excludes certain restricted/embedded platforms and names
   iOS; obtain NDI confirmation for the intended App Store distribution. The SDK
   permits specified object-code redistribution only within a bundled product;
   each developer/CI machine installs its own SDK. No SDK binary is in Git.
   See [NDI licensing](https://docs.ndi.video/all/developing-with-ndi/sdk/licensing)
   and [distribution requirements](https://docs.ndi.video/all/developing-with-ndi/sdk/software-distribution).
4. **Recording soak: failed.** Hardware QA exercised the attached USB capture device
   and Friday's NDI output with three physical/native remotes. USB movie writing
   failed twice with AVFoundation `-11800` / VideoToolbox `-12905` during the
   no-remote-preview baseline. Partial movies were retained. Source gaps and an
   approximately 17-second NDI audio/video duration mismatch also require
   investigation. The report includes resource samples and media checks. These
   recording findings have not been attributed to a particular change or patched
   speculatively.
5. **Platform accessibility and layouts.** Physical portrait/landscape layouts,
   iPhone light/dark appearance, and native Mac accessibility labels were checked.
   Full VoiceOver, larger text, increased contrast, reduced motion, iPad multitasking,
   and keyboard-only Mac QA remain unverified.

`bin/verify-remote-archive.swift <archive-path>` checks discovery declarations,
privacy/notice resources, the Mac runtime, the absence of a Mac runtime in iOS,
and a fully opaque compiled accent color.
It rejects the earlier iOS archive that reproduced an incorrect runtime embedding;
the corrected iOS archive passes.

Archive/export commands (use signing credentials configured for the intended team):

```sh
xcodebuild archive -workspace ISORecorder.xcworkspace -scheme ISORemote \
  -destination 'generic/platform=iOS' -archivePath /tmp/ISORemote-iOS.xcarchive
xcodebuild -exportArchive -archivePath /tmp/ISORemote-iOS.xcarchive \
  -exportOptionsPlist Distribution/ISORemote-iOS.plist -exportPath /tmp/ISORemote-iOS
xcodebuild archive -workspace ISORecorder.xcworkspace -scheme ISORemote \
  -destination 'generic/platform=macOS' -archivePath /tmp/ISORemote-macOS.xcarchive
xcodebuild -exportArchive -archivePath /tmp/ISORemote-macOS.xcarchive \
  -exportOptionsPlist Distribution/ISORemote-macOS.plist -exportPath /tmp/ISORemote-macOS
```

The same Developer ID export options apply to an ISORecorder archive. Keep the PR
in draft until the outstanding distribution, physical-network, and soak results
are available.
