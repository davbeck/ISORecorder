# NDI recording timing and buffering — November 5–6, 2026

These fixes are based on main `0286f12`, separately from ISORemote PR #4.
PR #7 contains the source-clock and NDI recording-queue changes. CPU packed-video
conversion and its tests have moved to independent
[PR #8](https://github.com/davbeck/ISORecorder/pull/8).

## NDI audio timing

Unmodified main reproduced the duration error in a five-minute recording:

| Run | Video | NDI AAC audio |
| --- | ---: | ---: |
| Main baseline | 303.428 s | 1479.957 s |
| Instrumented reproduction | 27.968 s | 55.488 s |

The instrumented receiver first delivered a cached video timestamp of
`1793947130.5302403`. Live audio arrived about seven milliseconds later at
`1793947157.9765575`, roughly 27.44 seconds ahead. `FrameSourceClock` retained the
cached picture's anchor because it only recognized backward timestamp changes.
Consequently the next recording started its audio timeline in the past and
inserted leading silence. Video's session-end trimming concealed the same clock
error in its container duration.

The clock now recalibrates when source time advances by at least one second
beyond elapsed host time. Ordinary delayed delivery, outages, and small audio/
video offsets preserve their existing mapping. Deterministic tests reproduce the
wrong clock and misplaced/lengthened audio before the fix, then verify decoded
audio duration and signal placement in both separate and combined recordings.

## NDI recording queue

The first fixed soak still set an NDI interruption flag despite continuous video.
Follow-up found that the bridge always requested a one-frame upstream queue,
ignoring the recording consumer's requested 240-frame capacity. A deterministic
three-boundary burst lost two boundaries before the fix. The bridge now carries
the requested buffer depth upstream; recording and low-latency tests both pass.
Stop summaries include audio/video drop counts and gap flags.

## Validation after the PR split

The NDI-only branch passes all 256 workspace tests in 28 suites, independently of
CPU conversion. `bin/format` made no changes, and `git diff --check` passes.
Recombining the two split branches reproduces the original source and test tree
exactly; the split did not change either implementation.

## Historical hardware validation

The following hardware runs tested the combined implementation before the PR
split. Candidate `b660a5e` contained both these NDI fixes and CPU video conversion.
They remain integration evidence for both changes; the isolated PR branches have
not had another physical soak since the split. The investigation used separate
homes and recording directories, with retention, volume management, and
ProPresenter automation disabled.

- The clock/conversion build recorded USB and Friday NDI for 1202.75 seconds.
  All four outputs finalized and fully decoded with strict FFmpeg error detection.
- After the NDI queue fix, ten additional start/stop cycles produced 40 fully
  decodable files. All 20 source-session summaries reported zero finalization
  failures, zero dropped audio/video frames, and `interrupted: false`.
- The November 6 follow-up recorded moving USB footage and Friday NDI from
  08:22:20 to 08:42:22 Pacific, for 1202.834 seconds including stop/finalization.
  All four files finalized and fully decoded. Both source sessions reported zero
  app-side drops, finalization failures, and interruption flags.
- The combined candidate passed all 258 workspace tests, including a rerun during
  the moving-footage capture that added concurrent codec workload.

| Friday NDI output | Video duration | AAC audio duration |
| --- | ---: | ---: |
| First clock/conversion soak | 1202.725000 s | 1202.794667 s |
| November 6 moving-footage follow-up | 1202.753333 s | 1202.858667 s |

The first AAC file declares 2112 priming samples to skip. Its container-duration
difference is approximately 70 ms, replacing the reproduced excess of 27 seconds
and the original 17-second mismatch. That movie has 36,082 packets, with no
duplicate presentation timestamps or missing-frame intervals and a maximum step
of 33.334 ms.

The November 6 NDI movie has 36,084 packets and no duplicate presentation
timestamps. It has one 33.334 ms gap between frames at 311.010000 and 311.076667
seconds, a 66.667 ms presentation step. Its session flags video and audio gaps
despite zero reported app-side drops. This was not a gap-free NDI soak, and the
recording does not establish where the missing interval arose.

## Input timing limits

A direct SDK receiver, outside ISORecorder, measured 38 incoming audio timestamp
gaps larger than one PCM sample in 20 seconds, up to 16.667 ms. These irregularities
are present before the recorder's buffering and remain visible in its gap indicator.

A further 120-second direct SDK capture, with ISORecorder closed, received 3600
video frames and 7199 audio frames with zero SDK-reported audio/video drops. It
again exposed an old cached startup picture, with the next live picture timestamp
102.467 seconds ahead. After that startup jump, no video gap recurred in the sample.
The raw audio had 227 timestamp gaps larger than one PCM sample, up to 16.667 ms.
This corroborates the cached-startup and incoming-audio findings; it does not
locate the isolated video gap from the earlier recording.

Friday's NDI input was silent. Physical checks establish timeline lengths;
audible live-NDI synchronization remains unverified. Automated tone fixtures
verify actual decoded audio placement.

Baseline and diagnostic artifacts remain under `/tmp/isorecorder-recording-*-home`.
The moving-footage files are under
`/tmp/isorecorder-moving-usb-2026-11-06-home/Recordings/2026-11-06`.
`/tmp/isorecorder-moving-usb-summary.json` records packet timing, stop summaries,
and decoding results; `/tmp/isorecorder-ndi-moving-usb-followup.jsonl` contains the
direct SDK sample. Original recordings and user settings were preserved.
