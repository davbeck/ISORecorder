# Isolated process architecture

Status: proposed implementation plan. This PR changes documentation only.

## Objective

Keep recording available when a window, network service, source SDK, or encoder fails. A background coordinator is the authority for configuration, recording sessions, and child-process lifecycle. macOS restarts the coordinator after a crash. A user preference controls whether the recording service starts at login. The UI can connect and disconnect independently.

```mermaid
flowchart TD
    OS[macOS launchd] --> C[Background coordinator]
    UI[ISORecorder UI] <-->|Commands and state| C
    C <-->|Commands and health| W[HTTP and WebSocket process]
    C <-->|Commands and health| S1[Source worker 1]
    C <-->|Commands and health| S2[Source worker 2]
    R[Remote clients] <--> W
    S1 -->|IOSurface previews| UI
    S2 -->|IOSurface previews| UI
    S1 --> F1[Recording files 1]
    S2 --> F2[Recording files 2]
```

The coordinator owns and supervises the web server process, rather than running HTTP or WebSocket handlers itself. Each enabled capture source gets a dedicated worker; paired camera and microphone inputs that form one recording belong to the same worker. Raw recording frames never pass through the coordinator.

## Ownership

| Process | Owns | Failure boundary |
| --- | --- | --- |
| Coordinator | Configuration persistence and migration, source discovery/catalog, desired recording state, session journal, automation decisions, child supervision, client authorization policy | System restarts it; clients reconnect and reconcile |
| Source worker | Its capture SDK/device, timestamp normalization, conversion, audio/video encoders, writers, file finalization, preview buffer pool | Only that source loses capture; restart creates a new segment |
| Web server | HTTP/WebSocket listeners, request decoding, connections, response delivery, remote preview encoding | Recording and local UI continue during a restart |
| UI | Windows, presentation state, preview rendering, permission onboarding, user commands | Closing or crashing the UI does not stop recording |

Keep reusable recording and domain behavior in `ISORecorderShared`; use small executable entry points for process roles. Move ownership out of current UI-scoped services incrementally. `StreamSession` belongs in the source worker; `HTTPAutomationServer` and the network portions of `RemoteControlService` belong in the server. Automation that starts/stops recording belongs in the coordinator, not in a request handler. Validate discovery isolation too: SDK discovery that can crash should eventually use a helper rather than undermine the coordinator boundary.

## System supervision and login preference

Use a per-user launch agent in the logged-in user session. No privileged daemon or root installation is needed. Capture permissions and user-selected destinations must work in that session.

Prefer bundled service registration through `SMAppService.agent(plistName:)` for persistent background operation. Show actual registration/approval status, including when macOS disables the service. Opening the UI connects to the coordinator's authenticated local endpoint and starts it through the service mechanism when necessary. Never launch a second unmanaged coordinator as a fallback.

Two lifecycle modes must be supported:

- **Start at login enabled:** persistently register the bundled agent; launchd starts it at login and restarts abnormal exits.
- **Start at login disabled:** a manual app/service start activates system supervision for this login session only. The service remains available after closing the UI and restarts after a crash, but does not start at the next login.

First prove the second mode in a signed lifecycle spike. Evaluate a session-only `launchctl bootstrap` of the bundled agent when persistent `SMAppService` registration is absent. Keep a single service label and explicitly handle switching registration modes; do not mix two loaded coordinators. Verify supported behavior on the deployment OS before selecting the implementation. If switching requires unloading a live coordinator, defer that transition until recording finishes and show the pending preference accurately.

Do not assume `RunAtLoad = false` overrides crash-restart policy: the installed `launchd.plist(5)` documentation states that `KeepAlive`/`SuccessfulExit` imply an initial launch. Unconditional `KeepAlive` also conflicts with intentional shutdown. Validate abnormal-exit restart, clean stop, crash throttling, login, logout, and disabled registration as separate cases. This lifecycle proof is a prerequisite for integration, not a detail to leave until release.

User-visible semantics:

- Closing a window or quitting the UI leaves background recording running.
- “Stop Recording” finalizes the current recordings while the service stays available.
- “Stop Background Service” drains workers and server, then exits cleanly without an immediate restart. Starting the UI again may explicitly restart it.
- Launch at login starts the service, not an unsolicited recording. Any automatic recording behavior follows existing explicit automation settings.
- Logout and system shutdown request bounded finalization; session-only supervision ends at logout.

## Control protocol and authority

Use authenticated local XPC for commands, state, and lifecycle events. Validate peer signing identity and role; sharing a UID alone is insufficient authorization. Define versioned, Sendable message types with source IDs, session IDs, worker generations, request IDs, and configuration revisions. Negotiate protocol compatibility before accepting commands or surfaces.

The coordinator is the only configuration writer. Preserve existing decoding and migration behavior when moving `@Shared(.configuration)` ownership. UI and server maintain snapshots plus revisioned updates and request a fresh snapshot after reconnect. Keep configuration secrets out of general snapshots and diagnostics.

Start/stop commands must be idempotent across reconnects. Journal accepted intent before acknowledging it; distinguish accepted, starting, recording, stopping, failed, and finalized states. A global start is not an atomic transaction across devices: report partial success per source and make retries target only the missing work. Never replay a stale start after a newer stop.

Record persistent session IDs, segment paths, worker generation, desired state, and finalization status. Avoid persisting high-frequency frame telemetry. Use atomic persistence and test crash points around command acceptance and journal updates.

## Preview transport

Use IOSurface-backed pixel buffers with explicit transferable rights for local previews. Prefer existing shareable capture buffers; otherwise copy/convert into a bounded pool. Keep control messages small and separate from pixel storage. The prototype used Mach-port transfer; the implementation spike must validate the signed XPC transport of surface capabilities and its ownership rules.

Route subscription setup through the coordinator, then send surface capabilities directly from the worker to each authorized consumer. Avoid coordinator pixel conversion or forwarding. One slow consumer must not hold the recording path or another consumer hostage: use bounded credits, drop stale previews, and return credits on release/disconnect. Retain buffers until GPU/display consumption completes, not merely until the IPC callback returns. Tag frames with generation and sequence to reject stale acknowledgements after restart.

The web server may subscribe for remote previews and encode them for network delivery. IOSurface sharing is local only. Bound remote preview rate, dimensions, and encoding work; a slow client must not exhaust worker buffers. Measure multi-consumer behavior rather than assuming the single-consumer prototype proves it.

## Failure and recovery policy

| Failure | Intended response |
| --- | --- |
| UI exits or hangs | Recording continues; preview credits are reclaimed on disconnect |
| HTTP/WebSocket process crashes | Coordinator restarts it with backoff; remote clients reconnect and fetch state |
| Source worker crashes | Other sources continue; preserve partial files and start a uniquely named replacement segment if recording is still desired |
| Source stops delivering frames | Report stalled/unavailable separately from process death; recovery policy uses source-specific evidence |
| Coordinator crashes | launchd restarts it; reconcile journal, worker termination, and files before launching replacements |
| Repeated startup failure | Bounded retries and visible degraded state, not an unlimited spawn loop |
| Disk full or permission revoked | Report actionable per-source failure and finalize what can be finalized |

For the first production increment, workers detect coordinator connection loss, stop accepting commands, finalize independently, and exit. The new coordinator waits for exclusive source/session ownership to be released before replacement. Use OS-released locks or equivalent ownership primitives, generation tokens, and bounded cleanup; PID existence alone is insufficient. This favors safe recovery with a recording gap over duplicate capture or overlapping writers.

Continuing uninterrupted recording through coordinator replacement would require independent worker rendezvous, authentication, ownership transfer, and session adoption. Treat that as a later phase with separate tests, not an implicit promise of launchd restart. No process isolation can guarantee recovery from a kernel/GPU reset, hardware failure, or loss of power.

Exit monitoring detects crashes but not hangs. Add a control heartbeat and capture-progress telemetry with separate meanings. Establish source-specific thresholds from reproduced hangs; idle or disconnected sources are not automatically faulty. Killing a wedged worker can lose its unfinalized tail, so expose that outcome and retain evidence.

## Files, permissions, and distribution

Each worker exclusively owns its output files. Include session/source/generation in segment identity and never overwrite a prior attempt. Track finalized and incomplete files in the journal. Test fragmented recording recovery before promising a maximum loss window; early crashes may produce unusable files before the first fragment exists.

Validate camera/microphone TCC attribution, security-scoped destination access, NDI library loading, code signing, hardened runtime, sandbox assumptions, and nested helper packaging using a signed distributable build. The UI owns permission guidance, but prove the actual worker can capture and write after the UI exits and after login. Transfer scoped access using supported mechanisms and preserve access lifetime in the process doing I/O.

Updates must coordinate service shutdown, file finalization, helper replacement, and protocol compatibility. An old coordinator must reject incompatible new clients/helpers with a recoverable explanation. Include service disable/unregister and app removal in release validation.

## Evidence from the prototype

The prototype is stashed separately; no prototype implementation or raw measurements are included in this PR. Measurements were short runs on an M4 with 16 GiB RAM and are feasibility evidence rather than production acceptance.

- Healthy three-source headless runs measured IPC p95 of 0.16–0.18 ms. Full-resolution preview preparation averaged approximately 1.53 ms for ProPresenter, 2.20–2.37 ms for visible phone video, and 0.006 ms for already shareable USB frames.
- USB recording continued through phone-worker crashes and a ten-second preview-consumer stall. Completed USB files decoded successfully, but small final-tail timestamp gaps remain unexplained.
- ProPresenter froze again after a restart; an independent receiver also observed missing video. The final three-source CPU baseline was invalid and excluded. These observations do not establish the sender failure's cause.
- Phone video became visible at 1080p60 after reboot, but audio sender timecodes remained zero. Healthy phone A/V recording and audiovisual synchronization remain unverified.
- Total process-isolation overhead versus the current single-process app, long-duration stability, multi-consumer buffer lifetime, and signed background-service behavior were not established.

## Delivery sequence and acceptance

1. **Lifecycle and packaging spike.** Signed coordinator under system supervision, authenticated UI connection, persistent and session-only modes. Demonstrate crash restart, no next-login start when disabled, clean intentional stop, permission approval/denial, and no duplicate coordinator during mode changes.
2. **Coordinator authority.** Move configuration/session ownership and automation out of the UI; add journal and versioned command protocol. Test reconnect snapshots, duplicate commands, partial starts, migrations, and crash-point reconciliation with injected clocks/dependencies.
3. **One real source worker.** Move existing capture and `StreamSession` into a worker. Prove exclusive ownership, graceful coordinator-loss finalization, crash recovery to a new segment, and destination access without an open UI.
4. **IOSurface previews.** Port only demonstrated prototype mechanisms. Test retained pixels, bounded memory, right cleanup, generation changes, UI disconnects, and independent UI/server subscribers.
5. **Web server isolation.** Move HTTP/WebSocket handling into its own supervised process. Preserve existing protocol compatibility and authorization. Kill/restart it during recording and verify local operation plus remote reconnection.
6. **Recovery and performance qualification.** Add deterministic fault tests and controlled hardware runs, then staged rollout behind a feature flag. Keep the existing path available until acceptance evidence is complete.

For qualification, compare the current single-process app and isolated implementation using identical sources, codecs, recordings, preview sizes, and visible UI. Run matched baseline/preview configurations, including recording enabled, with repeated order-balanced trials. Abort performance comparisons when any source fails preparation or delivery verification.

Measure CPU across all processes, footprint, GPU work, surface preparation, IPC and displayed-frame latency, dropped frames, audio continuity, file timestamps, A/V synchronization, and restart gaps. Verify final files independently with packet analysis and full decode. Run a multi-hour soak plus source disconnects, worker/server/coordinator kills, consumer stalls, disk errors, and login/logout. Agree on CPU/memory budgets after the matched baseline; require bounded memory, no duplicate writers, and continued healthy-source recording during unrelated worker/server failures before rollout.

Use Swift Testing and dependency-controlled clocks for state-machine tests, without `.serialized` or sleeps that conceal races. Run focused suites during implementation and the full workspace suite for cross-cutting integration changes. Keep workarounds only when a reproduction or test demonstrates their need.

## References

- [Apple SMAppService documentation, via Sosumi](https://sosumi.ai/documentation/servicemanagement/smappservice): bundled helper registration, approval state, and service types.
- `launchd.plist(5)` on the target macOS: `KeepAlive`, `SuccessfulExit`, `RunAtLoad`, Mach services, and throttling. Recheck the deployment OS during the lifecycle spike.
