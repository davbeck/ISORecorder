# ISORemote physical QA — November 5, 2026

Remote discovery, preview playback, controls, and recovery pass the checks below.
Recording reliability does **not** pass the soak: two USB writer failures and an
NDI audio timing mismatch remain unresolved. Keep PR #4 in draft.

## Build and environment

- PR #4 is rebased onto `0286f12`, including the merged audio crash fix (PR #5)
  and preview state-warning fix (PR #6).
- Physical sessions used the integration build at `3f65926`, with UI fixes at
  `e6bfbd9`. It contains the same product changes as the final rebased branch;
  the final additional change fixes the dashboard snapshot fixture's display scale.
- Mac: macOS 26.6.2, build 25G83; Xcode 27.2. Both Mac apps run natively.
- iPhone 13 Pro and iPad Pro 12.9-inch (sixth generation): OS 27.0.1, development
  signed device builds. The paired iPhone 16 Pro was not used.
- USB capture: 1920×1080, approximately 60 fps; mono PCM recording at 96 kHz.
- `FRIDAY.LOCAL (Friday - NDI 1)`: 1920×1080, 30 fps; eight incoming audio channels,
  recorded with the existing stereo AAC configuration at 48 kHz.
- ProPresenter 22 on `friday.local:50001` supplies NDI and real automation events.

The recorder used `/tmp/isoremote-device-qa-home`, a separate recording folder,
disabled volume mounting/unmounting, and disabled old-recording deletion. The QA
recorder UUID was `03A7C4EB-D916-4844-8578-1EF9EFDBBD09`. Diagnostic WebSocket clients
checked that exact identity before observing or controlling it.

## Functional results

| Check | Result |
| --- | --- |
| Bonjour discovery and recorder selection | Pass on Mac, iPhone, and iPad. The iPad also displayed the test suite's independent recorder without switching selection. |
| Direct Friday NDI and USB proxy previews | Pass on all three clients. Both live test patterns and changing USB footage were observed. |
| Audio meters | Live USB levels and all eight silent NDI channel labels displayed. Audible NDI audio synchronization was not established. |
| Record, chop, and stop | Exercised from all three clients; shared dashboard state and finalized section files followed the commands. |
| Rename | Mac and iPhone changes propagated to the other dashboards. iPad rename Save/Cancel controls were checked after the color fix. |
| Logs | iPad history, subsequent live start entries, severity filtering, CPU/footprint telemetry, and the populated system share sheet worked. No logs were sent to another person. |
| HTTP automation | Isolated recorder accepted the legacy HTTP start request while WebSocket clients were supported. Transport failure independence remains covered by integration tests. |
| Background/foreground | Returning mobile clients restored selection, connection, and live previews. |
| Recorder restart | Clients showed last-known/disconnected state, disabled commands, and released previews. They automatically recovered when the same recorder returned on port 62328 instead of 62323. |
| Layout/appearance | iPhone and iPad portrait/landscape layouts checked; iPhone light/dark checked; original phone appearance restored. |
| ProPresenter capture automation | Enabling capture-driven control in the QA configuration made real capture start/stop start/stop ISORecorder. |
| ProPresenter item automation | Triggering `01 - Element Layering`, then `02 - Text Attributes`, renamed and chopped both sources. |

Friday's original `09 - Media Backgrounds`, slide index 1, was restored with no
active playlist. Capture was stopped and its Movies destination restored. Only a
temporary capture in Friday's `/private/tmp` was created; fixture documents were
not edited. Capture-driven control was returned to its original disabled value in
the local QA configuration.

## Reproduced UI fixes

The accent asset specified alpha as `"1"`, which `assetutil` showed compiling to
`0.00392156862745098` (1/255). This made iOS pencil and rename actions effectively
invisible. Using `"1.000"` produces compiled alpha 1. The archive verifier now
rejects the old compiled asset and accepts the corrected one. Physical screenshots
show the Save/Cancel controls before and after the fix.

Silent audio peaks (`-140`) wrapped inside a 25-point frame. The label now takes
its natural width with a 25-point minimum and trailing alignment. Physical devices
show one-line values; all three native dashboard snapshots now include a silent
channel. The snapshot window now fixes its backing scale at 2 to match its bitmap;
otherwise font rasterization changed with the desktop display. The reviewed
fixtures pass normal comparison after this change.

PR #6 moves preview resolution publication out of layer rendering. Its native
regression reproduces three SwiftUI state-update warnings before the change and
none after. A unified-log query over both actual QA recorder processes also found
no `Modifying state during view update` messages during USB/NDI preview use.

## Recording findings and limits

The first multi-device recording ran from 20:27:42 to 20:39:11, then chopped to a
second section. Its USB stream reported 259 dropped audio frames and 82 dropped
video frames. These counters stayed constant after startup during the observed
portion. The first video files contain brief timestamp gaps: up to 18.3 ms for
USB and 100 ms for NDI. Subsequent short recordings had continuous video timing.

During the 20:46:44–21:04:02 recording, every remote preview was closed until
21:01:54. USB movie writing failed at **20:51:07** and **20:51:57**, both before the
remotes returned, with AVFoundation `-11800`, underlying VideoToolbox
`kVTPixelTransferNotSupportedErr` (`-12905`). The recorder recovered into a new
movie after each failure, and retained these `.mov.partial` artifacts:

- `20.46.44.680 qa iPhone USB Video.mov.partial`
- `20.51.08.306 qa iPhone USB Video.mov.partial`

Both partial movies are readable by `ffprobe`; a successful probe does not make
their failed finalization a passing recording result. The same baseline's NDI
video contains a gap up to 500 ms. These failures are not attributable to connected
remote preview demand. A same-input run on main is still needed before classifying
them as pre-existing; no speculative recording workaround is included in PR #4.

After the recorder restart, an iPad-controlled recording exposed an NDI timing
mismatch. Before/after its chop, video durations were **43.408 s / 64.247 s** for
both sources, while NDI AAC durations were **60.352 s / 81.216 s**. USB audio matched
its video. The NDI dashboard duration also ran ahead, consistently with the audio
file metadata. Incoming NDI audio was silent, so this was a container/timestamp
check, not a listening test. Its origin remains unverified.

An earlier set of 38 artifacts, including both partials, all passed `ffprobe`
metadata inspection. Sixty three-second video samples across the start, middle,
and end of those files decoded without decoder errors. One null-output timestamp
rounding warning disappeared when retaining the demuxer's time base. This is
sampled decoding, not a complete audiovisual synchronization or bitstream audit.

## Resource observations

The recorder's own metrics provided 60 one-second samples per window:

| Recording window (local time) | Mean CPU | Mean physical footprint |
| --- | ---: | ---: |
| No remote previews, 20:46:54–20:47:54 | 71.01% | 976.2 MB |
| Three remote dashboards, 21:02:55–21:03:55 | 85.91% | 1000.7 MB |

CPU is process CPU time divided by elapsed time, so 100% means one full core.
Separate five-second `nettop` observations showed about 26.9 kB/s outbound with
previews closed and 547.4 kB/s with three remotes. These are recorder-process
traffic samples, excluding Friday-to-remote direct NDI traffic. They were taken
at different recording lifecycle points and USB content changed during QA; they
are indicative observations, not a controlled performance benchmark or soak pass.

## Automated verification and remaining gates

The final branch, rebased onto `0286f12`, passes **275 workspace tests** (261
recorder, 7 protocol/transport, 7 remote feature/snapshot), including the merged
PR #6 warning test. Dashboard snapshots pass both a focused comparison and this
full workspace run, with the fixed window backing scale and record mode off.
Development-signed physical iOS and native Mac builds pass. Formatting and diff
whitespace checks pass. Compiled-asset checks reject the reproduced invisible
color and accept the corrected assets.

QA apps on both mobile devices were returned to Home. Both Mac QA apps were quit,
their listening ports released, and the Mac remote's original empty recorder
selection restored. Test recordings and diagnostics were retained.

Before release, investigate/retest the writer failures, NDI timing mismatch, and
source gaps. Full VoiceOver, larger text, increased contrast, reduced motion,
iPad multitasking, keyboard-only Mac operation, App Store validation, Developer ID
distribution, and NDI licensing remain open gates. Local artifacts and recordings
are retained under `/tmp/isoremote-*` for this machine's follow-up investigation.
