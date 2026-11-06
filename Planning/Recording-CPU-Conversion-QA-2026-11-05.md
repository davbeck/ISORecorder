# CPU recording-video conversion — November 5–6, 2026

This change is based on main `0286f12` and contains only packed-video conversion
and its regression tests. NDI clock recalibration and recording-queue fixes remain
in [PR #7](https://github.com/davbeck/ISORecorder/pull/7); ISORemote is PR #4.

## USB writer failures

The two original failures immediately followed GPU recovery:

- 20:51:07.263: Metal reported a command-buffer abort,
  `kIOGPUCommandBufferCallbackErrorInnocentVictim`; at 20:51:07.265 the writer
  reported `-12905`.
- 20:51:57.515: the same GPU abort preceded another writer `-12905` failure.

Both became AVFoundation `-11800` errors and prevented finalization. The capture
device supplied packed UYVY (`2vuy`), 1920×1080 at approximately 60 fps. This was
a failed GPU pixel conversion. The affected writer path is also present on main.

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

## Validation after the PR split

The CPU-conversion-only branch passes all 255 workspace tests in 29 suites,
independently of the NDI fixes. `bin/format` made no changes, and
`git diff --check` passes. Recombining the split branches reproduces the original
source and test tree exactly; the split did not change either implementation.

## Historical combined hardware validation

These physical runs were completed before the PR split. Candidate `b660a5e`
contained CPU conversion and the NDI fixes now kept in PR #7. The hardware
evidence applies to that combined implementation; an isolated CPU-only physical
soak has not been repeated since the split. The investigation used separate
homes and recording directories, with retention, volume management, and
ProPresenter automation disabled.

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

GPU recovery was observed in the original system logs; another GPU reset was not
deliberately induced. This change removes GPU dependence from the failing
packed-video conversion stage. It does not establish immunity of the hardware
encoder or other system components to GPU failure.

NDI timing and source-gap findings are documented with PR #7. In particular, the
moving follow-up has one isolated NDI video timestamp gap of unresolved origin,
and Friday's silent NDI input cannot establish audible live synchronization.

Recordings and diagnostics remain under `/tmp/isorecorder-recording-*-home` and
`/tmp/isorecorder-moving-usb-2026-11-06-home`. The moving-run packet, motion,
resource, finalization, and decoding results are retained in
`/tmp/isorecorder-moving-usb-summary.json`. Original recordings and user settings
were preserved. No physical footage was uploaded.
