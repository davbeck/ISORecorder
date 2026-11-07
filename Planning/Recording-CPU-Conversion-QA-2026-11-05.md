# CPU recording-video conversion — November 5–6, 2026

This implementation branch was created from `0286f12` and contains packed-video
conversion and its regression tests. The NDI clock and recording-queue changes
were delivered separately in the now-merged
[PR #7](https://github.com/davbeck/ISORecorder/pull/7). The measurements below do
not imply that this branch was rebased onto those changes.

## Current assessment

The isolated CPU implementation now has direct evidence of preserving the USB
H.264 writer through natural GPU recovery. That benefit has a measurable ongoing
CPU cost and is narrower than making the recording pipeline GPU independent.

Defer merging this PR until
[PR #9](https://github.com/davbeck/ISORecorder/pull/9) and validation of remaining
UYVY inputs establish where CPU conversion is still needed. PR #9 is open and
unmerged as of this update. It selects compatible native capture formats; the
tested USB device then supplies NV12, so this PR's `2vuy`-only converter does not
run for that source. Native UYVY sources, including NDI, remain possible users of
the converter, but their fault-survival benefit has not been verified separately.

## USB writer failures

The two original failures immediately followed GPU recovery:

- 20:51:07.263: Metal reported a command-buffer abort,
  `kIOGPUCommandBufferCallbackErrorInnocentVictim`; at 20:51:07.265 the writer
  reported `-12905`.
- 20:51:57.515: the same GPU abort preceded another writer `-12905` failure.

Both became AVFoundation `-11800` errors and prevented finalization. The capture
device supplied packed UYVY (`2vuy`), 1920×1080 at approximately 60 fps. Both
original `.mov.partial` files were fully decoded during the later investigation,
with strict FFmpeg error detection and no decoder errors. Their aggregate video
packet spans were about 2.19 seconds shorter than the continuous PCM, with
additional picture-update holds at recovery boundaries.

Matching system reports identify `avconferenced` GPU lockups, while ISORecorder's
commands were marked as innocent victims of GPU recovery. Subsequent traces
confirm GPU pixel transfers in capture and encoding. This supports a collateral
pixel-transfer failure; it does not establish that UYVY or ISORecorder caused the
originating GPU fault. The underlying driver, shader, or hardware cause remains
unidentified.

## Isolated baseline and CPU-only comparison — November 6

Separate homes and recording directories were used, with retention, volume
management, and ProPresenter automation disabled. No GPU fault was deliberately
injected. These were sequential natural-event observations in this QA setup,
not deterministic trials or a production failure-rate estimate.

| USB/H.264 run | Natural GPU events | Writer outcome | Video packet span | Continuous PCM duration |
| --- | ---: | --- | ---: | ---: |
| Unmodified `0286f12`, 16:56–17:06 Pacific | 2 | Two failed finalizations; three movies, including two partials | 588.421667 s, summed across movies | 600.366823 s |
| CPU-only implementation `9ccecff`, 17:06–17:16 Pacific | 3 | One movie; no writer restart or finalization failure | 600.553334 s | 600.584521 s |

The baseline's summed video packet spans were about **11.95 seconds shorter**
than its continuous audio. Existing recovery salvaged the recording, but its
coverage deficit was substantially more than a few frames. This is a cumulative
span comparison, not an exact alignment of the event boundaries; filenames are
creation times and replacement writers may consume queued source timestamps.
The baseline also had other timing gaps, so not every omitted picture can be
attributed to the GPU events.

The CPU movie contains 36,030 packets and has a maximum PTS step of **33.334 ms**.
Four steps exceed 25 ms: three near the GPU events and one near stop, all
33.333–33.334 ms. Its audio/video span difference is **31.187 ms**. All USB outputs
from both runs, including the baseline partials, fully decode with strict FFmpeg
error detection, exit 0 and no decoder diagnostics. Duration comparisons do not
establish perceptual audio/video synchronization.

The CPU run still received Metal/CMIO `-12905` errors in capture, and its
interrupted flag remained true. The verified benefit is preserving the movie
writer, not eliminating every interruption or GPU-dependent stage.

The original November 5 events and the first new baseline event were
`avconferenced` signature 579, firmware-detected lockup. The second new baseline
event was signature 675, MMU interrupt. All three CPU-run events were signature
675, matching that second baseline event. They demonstrate survival of a GPU
recovery class that failed the baseline writer; the candidate was not exposed
to every GPU failure class.

Friday NDI and the iPhone did not establish a clean NDI recording comparison in
this investigation. The old baseline had invalid NDI timing, and the iPhone later
supplied frames with a constant zero timecode. Exclude those sources from the
USB fault-survival conclusion. Physical HEVC fault survival was not tested.

## Conversion and regression coverage

For H.264 and HEVC, packed UYVY is converted to the encoder's NV12 input using
CPU vImage operations and a reusable pixel-buffer pool. Luma values and color
attachments are preserved; chroma is subsampled for the encoder's existing 4:2:0
output. The conversion itself does not use Metal. ProRes, alpha, and other input
formats retain their existing paths. Both separate and combined writers use the
conversion.

Tests exercise unaligned row strides, distinct luma/Cb/Cr values, color metadata,
sample timing, and decoded H.264/HEVC output in both writer layouts. Changing
pictures verify that pool reuse and encoder lookahead preserve earlier frames.
A standalone optimized benchmark converted 300 1080p frames in 0.362 seconds,
averaging 1.207 ms per frame; this measures conversion alone, not total recording
cost.

## Measured GPU work and CPU cost

Recorder-specific Metal traces identify `VideoToolbox.VTMetalTransferSession`
work in both directions. The native-capture trace is from PR #9's corrected
implementation `030aaf3`, not the earlier one-line experiment.

| Trace | Capture NV12 → UYVY | Encoding UYVY → NV12 |
| --- | ---: | ---: |
| Baseline, approximately 21 s | 1,240 | 1,240 |
| CPU-only candidate, approximately 21 s | 1,236 | 0 |
| Native capture in PR #9, approximately 11 s | 0 | 0 |

CPU conversion removes the observed encoding transfer; capture still performs
GPU conversion. PR #9 instead avoids the tested USB device's unnecessary native
NV12 → UYVY → NV12 round trip. During that trace, 657 video frames flowed at 60 fps with no missing-frame
intervals while the recorder GPU-event summary was empty. No GPU reset was
observed during that native-capture run, so it is normal-operation and
transfer-removal evidence, not a direct GPU-fault-survival comparison.

An optimized standalone A/B harness fed identical changing UYVY frames to
AVAssetWriter. After compilation finished, two alternating-order rounds per codec
were paced at 60 fps, with 300 frames per case:

| 1080p codec | Additional process CPU at 60 fps | Peak RSS, baseline → CPU conversion |
| --- | ---: | ---: |
| H.264 | 9.4–12.3 percentage points of one core | Approximately 65 → 76–79 MiB |
| HEVC | 5.6–9.9 percentage points of one core | Approximately 65 → 79 MiB |

Here 100% CPU means one full core. These figures exclude VideoToolbox service CPU
and GPU work; they measure work in the recorder process, not whole-system energy.
Conversion alone measured 1.23–1.49 ms per 1080p frame and 5.28–6.49 ms per 4K
frame. The original 1.207 ms figure above is an earlier microbenchmark, not an
end-to-end CPU-cost comparison. Contended 4K throughput/RSS samples and varying
full-app resource windows are not suitable steady-state performance estimates.

## Automated validation

At implementation revision `9ccecff`, the CPU-only branch passed all 255
workspace tests in 29 suites, independently of the NDI fixes. That original
validation also passed formatting and whitespace checks. Recombining the split
branches reproduced the original source and test tree exactly.

The later investigation reran the focused converter suite: metadata/timing/plane
checks and all four H.264/HEVC separate/combined writer cases passed. These
healthy-path tests complement the isolated USB/H.264 GPU-event observations;
they do not independently establish hardware HEVC or NDI fault survival. The
260-test result reported in PR #9 belongs to its separate branch and is not a
new full-suite result for this PR.

## Historical combined hardware validation

These physical runs were completed before the PR split. Candidate `b660a5e`
contained CPU conversion and the NDI fixes now kept in PR #7. The hardware
evidence applies to that combined implementation and demonstrates normal-input
operation. The later isolated CPU-only GPU-event comparison is documented above.
These earlier runs also used separate homes and recording directories, with
retention, volume management, and ProPresenter automation disabled.

- The first clock/conversion build recorded USB and Friday NDI for 1202.75 seconds
  without writer errors or failed finalization. All four files fully decoded with
  strict error detection, and no `.partial` files remained. USB was displaying a
  static Netflix title screen during this run.
- The November 6 follow-up recorded moving USB fireplace footage and Friday NDI
  from 08:22:20 to 08:42:22 Pacific, for 1202.834 seconds including finalization.
  All four files finalized and fully decoded without errors. The USB session
  reported zero app-side drops, finalization failures, interruption flags, or
  audio/video gaps.
- The moving USB movie has 72,169 packets, no duplicate presentation timestamps,
  and no missing-frame intervals. Its maximum presentation step is 16.667 ms.
- Decoded frame pairs at 45, 300, 600, 900, and 1140 seconds all show motion.
  At 160×90 grayscale, mean absolute differences range from 11.62 to 16.01 on a
  0–255 scale. USB audio was active near the start and at ten minutes.
- The combined candidate passed all 258 workspace tests, including a rerun during
  capture that added concurrent codec workload. One-minute recorder RSS samples
  after those concurrent tests finished ranged from 207.6 to 266.5 MiB. In the
  first soak, samples after minute one ranged from 256.4 to 279.8 MiB. These are
  whole-recorder measurements, not isolated converter costs.

| USB output | Video duration | 96 kHz PCM duration |
| --- | ---: | ---: |
| First clock/conversion soak | 1202.728333 s | 1202.728063 s |
| Moving-fireplace follow-up | 1202.753333 s | 1202.820927 s |

The moving run's container-duration difference is 67.594 ms. Its video and PCM
audio fully decode. The first movie has 72,164 packets with continuous presentation
timestamps and a maximum step of 16.667 ms.

## Limits and artifacts

The isolated CPU-only run supplies direct USB/H.264 writer-survival evidence
through three natural GPU events. The sample remains small and sequential, and
no deterministic trigger or deliberate fault injection was used. The change
removes the measured encoding-side GPU transfer in this configuration; it does
not fix the originating `avconferenced` fault or establish immunity of capture,
preview, hardware encoding, NDI, other pixel formats, or every GPU failure class.

UYVY is a common real USB/NDI input, not merely a synthetic test format. However,
the evidence does not establish a UYVY-specific originating GPU defect or prove
that other formats are immune. Do not broaden the converter's format/codec scope
without a reproduced need. After native NV12 capture in PR #9, this converter is
bypassed for the demonstrated USB case; remaining native-UYVY/NDI benefit needs
its own verification before accepting the ongoing CPU cost.

NDI timing and source-gap findings are documented with PR #7. In particular, the
moving follow-up has one isolated NDI video timestamp gap of unresolved origin,
and Friday's silent NDI input cannot establish audible live synchronization.

Recordings and diagnostics remain under `/tmp/isorecorder-recording-*-home` and
`/tmp/isorecorder-moving-usb-2026-11-06-home`. The moving-run packet, motion,
resource, finalization, and decoding results are retained in
`/tmp/isorecorder-moving-usb-summary.json`. Original recordings and user settings
were preserved. No physical footage was uploaded.

Additional November 6 artifacts are retained locally under
`/tmp/isorecorder-pr8-review`: `baseline-media-audit.json`,
`cpu-media-audit.json`, the baseline/CPU recorder GPU summaries, GPU-context logs,
and `gpu-cause-followup.txt`. Standalone benchmark results are under
`/tmp/pr8-conversion-experiment` (`summary.json`, `results-rt.jsonl`, and the
Swift harness). Final PR #9 normal-operation and format-reconfiguration evidence
is under `/tmp/isorecorder-native-pr-qa-fixed`, including `hardware-summary.json`
and `native-pr-recorder-gpu-summary.json`. These local artifacts and physical
footage were not uploaded to GitHub.
