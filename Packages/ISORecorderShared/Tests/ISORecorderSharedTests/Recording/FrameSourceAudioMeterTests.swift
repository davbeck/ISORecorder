import CoreMedia
import Dependencies
import Foundation
import Testing
@testable import ISORecorderShared

@MainActor
@Suite("FrameSourceAudioMeter", .serialized)
struct FrameSourceAudioMeterTests {
	let now = LockIsolated(Date(timeIntervalSinceReferenceDate: 0))

	/// Starts the meter and returns only after the mock source has registered its subscriber.
	private func startMeter(
		_ meter: FrameSourceAudioMeter,
		source: MockFrameSource,
	) async -> Task<Void, Never> {
		let task = Task {
			await meter.start()
		}
		await source.waitForSubscriber()
		return task
	}

	// MARK: - Basic Functionality

	@Test
	func initialStateHasEmptyLevels() {
		withDependencies {
			$0.date = DateGenerator { now.value }
		} operation: {
			let mockSource = MockFrameSource(hasAudio: true, hasVideo: false)
			let meter = FrameSourceAudioMeter(source: mockSource)

			#expect(meter.channelLevelsDB.isEmpty)
			#expect(meter.peakLevelsDB.isEmpty)
		}
	}

	@Test
	func processesAudioFramesAndUpdatesLevels() async throws {
		try await withDependencies {
			$0.date = DateGenerator { now.value }
		} operation: {
			let mockSource = MockFrameSource(hasAudio: true, hasVideo: false)
			let meter = FrameSourceAudioMeter(source: mockSource)

			let task = await startMeter(meter, source: mockSource)
			defer { task.cancel() }

			// Send an audio frame with a 440Hz sine wave at amplitude 0.5
			// RMS of sine wave with amplitude A is A/sqrt(2) ≈ 0.354 for A=0.5
			// dBFS = 20*log10(0.354) ≈ -9 dB
			let audioFrame = TestAudioFrame(
				presentationTime: CMTime(value: 1, timescale: 48000),
				numberOfChannels: 2,
			)
			mockSource.send(.audio(audioFrame))
			mockSource.finish()
			await task.value

			#expect(meter.channelLevelsDB.count == 2)
			#expect(meter.peakLevelsDB.count == 2)

			// Verify levels are in expected range (around -9 dB for 0.5 amplitude sine)
			for level in meter.channelLevelsDB {
				#expect(level != nil)
				if let level {
					#expect(level > -15 && level < -5, "Expected level around -9 dB, got \(level)")
				}
			}
		}
	}

	@Test
	func ignoresVideoFrames() async throws {
		try await withDependencies {
			$0.date = DateGenerator { now.value }
		} operation: {
			let mockSource = MockFrameSource(hasAudio: true, hasVideo: true)
			let meter = FrameSourceAudioMeter(source: mockSource)

			// Send only video frames
			let videoFrame = TestVideoFrame(presentationTime: CMTime(value: 1, timescale: 30))
			await meter.process(.video(videoFrame))

			// Should still be empty since only video frames were sent
			#expect(meter.channelLevelsDB.isEmpty)
			#expect(meter.peakLevelsDB.isEmpty)
		}
	}

	// MARK: - Peak Hold Behavior

	@Test
	func peakLevelsTrackMaximumWithinTimeframe() async throws {
		try await withDependencies {
			$0.date = DateGenerator { now.value }
		} operation: {
			let mockSource = MockFrameSource(hasAudio: true, hasVideo: false)
			let meter = FrameSourceAudioMeter(
				source: mockSource,
				peakHoldTimeframe: CMTime(seconds: 2, preferredTimescale: 48000),
			)

			// Send a frame
			let loudFrame = TestAudioFrame(
				presentationTime: CMTime(value: 48000, timescale: 48000), // 1 second
				numberOfChannels: 2,
			)
			await meter.process(.audio(loudFrame))

			let peakAfterLoud = meter.peakLevelsDB.first.flatMap(\.self) ?? -100

			// Send another frame with same amplitude at different time
			let quieterFrame = TestAudioFrame(
				presentationTime: CMTime(value: 96000, timescale: 48000), // 2 seconds
				numberOfChannels: 2,
			)
			await meter.process(.audio(quieterFrame))

			// Peak should still be the same or close since both have same amplitude
			let peakAfterQuiet = meter.peakLevelsDB.first.flatMap(\.self) ?? -100
			#expect(abs(peakAfterLoud - peakAfterQuiet) < 1, "Peak levels should be similar, got \(peakAfterLoud) and \(peakAfterQuiet)")
		}
	}

	@Test
	func oldLevelsAreRemovedAfterPeakHoldTimeframe() async throws {
		try await withDependencies {
			$0.date = DateGenerator { now.value }
		} operation: {
			let mockSource = MockFrameSource(hasAudio: true, hasVideo: false)
			let meter = FrameSourceAudioMeter(
				source: mockSource,
				peakHoldTimeframe: CMTime(seconds: 1, preferredTimescale: 48000),
			)

			// Send first frame at time 0
			let frame1 = TestAudioFrame(
				presentationTime: CMTime(value: 0, timescale: 48000),
				numberOfChannels: 1,
			)
			await meter.process(.audio(frame1))

			// Send second frame at time 2 seconds (beyond the 1 second peak hold)
			let frame2 = TestAudioFrame(
				presentationTime: CMTime(seconds: 2, preferredTimescale: 48000),
				numberOfChannels: 1,
			)
			await meter.process(.audio(frame2))

			// The first frame should be removed from history
			// since it's outside the peak hold timeframe relative to the latest frame
			#expect(meter.channelLevelsDB.count == 1)
		}
	}

	// MARK: - Channel Handling

	@Test
	func handlesStereoAudio() async throws {
		try await withDependencies {
			$0.date = DateGenerator { now.value }
		} operation: {
			let mockSource = MockFrameSource(hasAudio: true, hasVideo: false)
			let meter = FrameSourceAudioMeter(source: mockSource)

			let stereoFrame = TestAudioFrame(
				presentationTime: CMTime(value: 1, timescale: 48000),
				numberOfChannels: 2,
			)
			await meter.process(.audio(stereoFrame))

			#expect(meter.channelLevelsDB.count == 2)
			#expect(meter.peakLevelsDB.count == 2)
		}
	}

	@Test
	func handlesMonoAudio() async throws {
		try await withDependencies {
			$0.date = DateGenerator { now.value }
		} operation: {
			let mockSource = MockFrameSource(hasAudio: true, hasVideo: false)
			let meter = FrameSourceAudioMeter(source: mockSource)

			let monoFrame = TestAudioFrame(
				presentationTime: CMTime(value: 1, timescale: 48000),
				numberOfChannels: 1,
			)
			await meter.process(.audio(monoFrame))

			#expect(meter.channelLevelsDB.count == 1)
			#expect(meter.peakLevelsDB.count == 1)
		}
	}

	@Test
	func handlesMultichannelAudio() async throws {
		try await withDependencies {
			$0.date = DateGenerator { now.value }
		} operation: {
			let mockSource = MockFrameSource(hasAudio: true, hasVideo: false)
			let meter = FrameSourceAudioMeter(source: mockSource)

			let multiChannelFrame = TestAudioFrame(
				presentationTime: CMTime(value: 1, timescale: 48000),
				numberOfChannels: 6, // 5.1 surround
			)
			await meter.process(.audio(multiChannelFrame))

			#expect(meter.channelLevelsDB.count == 6)
			#expect(meter.peakLevelsDB.count == 6)
		}
	}

	// MARK: - Multiple Frames

	@Test
	func processesMultipleFramesSequentially() async throws {
		try await withDependencies {
			$0.date = DateGenerator { now.value }
		} operation: {
			let mockSource = MockFrameSource(hasAudio: true, hasVideo: false)
			let meter = FrameSourceAudioMeter(source: mockSource)

			// Send multiple frames
			for i in 0 ..< 10 {
				let frame = TestAudioFrame(
					presentationTime: CMTime(value: CMTimeValue(i * 960), timescale: 48000),
					numberOfChannels: 2,
				)
				await meter.process(.audio(frame))
			}

			// Should have levels for 2 channels
			#expect(meter.channelLevelsDB.count == 2)
			#expect(meter.peakLevelsDB.count == 2)

			// All levels should be valid (not nil)
			for level in meter.channelLevelsDB {
				#expect(level != nil)
			}
		}
	}

	// MARK: - dB Level Accuracy

	@Test
	func audioLevelsAreBelowZeroDBFS() async throws {
		try await withDependencies {
			$0.date = DateGenerator { now.value }
		} operation: {
			let mockSource = MockFrameSource(hasAudio: true, hasVideo: false)
			let meter = FrameSourceAudioMeter(source: mockSource)

			// TestAudioFrame creates a sine wave with amplitude 0.5 (around -9 dBFS)
			let frame = TestAudioFrame(
				presentationTime: CMTime(value: 1, timescale: 48000),
				numberOfChannels: 2,
			)
			await meter.process(.audio(frame))

			// Levels should be below 0 dBFS (we're using 0.5 amplitude, so around -9 dB)
			for level in meter.channelLevelsDB {
				if let level {
					#expect(level < 0, "Audio levels should be below 0 dBFS")
				}
			}
		}
	}

	// MARK: - Preview Helpers

	@Test
	func previewCreatesCorrectChannelCount() {
		withDependencies {
			$0.date = DateGenerator { now.value }
		} operation: {
			let meter = FrameSourceAudioMeter.preview(level: -13, maxHold: -4, channels: 4)

			#expect(meter.channelLevelsDB.count == 4)
			#expect(meter.peakLevelsDB.count == 4)
		}
	}

	@Test
	func previewSetsCorrectLevels() throws {
		try withDependencies {
			$0.date = DateGenerator { now.value }
		} operation: {
			let meter = FrameSourceAudioMeter.preview(level: -13, maxHold: -4, channels: 2)
			let firstChannelLevel = try #require(meter.channelLevelsDB.first)
			let firstChannelPeak = try #require(meter.peakLevelsDB.first)

			// First channel should have level -13
			#expect(firstChannelLevel == -13)
			// First channel peak should be -4
			#expect(firstChannelPeak == -4)
		}
	}

	// MARK: - Edge Cases

	@Test
	func handlesChannelCountChange() async throws {
		try await withDependencies {
			$0.date = DateGenerator { now.value }
		} operation: {
			let mockSource = MockFrameSource(hasAudio: true, hasVideo: false)
			let meter = FrameSourceAudioMeter(source: mockSource)

			// First send mono
			let monoFrame = TestAudioFrame(
				presentationTime: CMTime(value: 1, timescale: 48000),
				numberOfChannels: 1,
			)
			await meter.process(.audio(monoFrame))
			#expect(meter.channelLevelsDB.count == 1)

			// Then send stereo - should expand to 2 channels
			let stereoFrame = TestAudioFrame(
				presentationTime: CMTime(value: 2, timescale: 48000),
				numberOfChannels: 2,
			)
			await meter.process(.audio(stereoFrame))
			#expect(meter.channelLevelsDB.count == 2)
		}
	}

	@Test
	func defaultPeakHoldTimeframeIsTwoSeconds() {
		withDependencies {
			$0.date = DateGenerator { now.value }
		} operation: {
			let mockSource = MockFrameSource(hasAudio: true, hasVideo: false)
			let meter = FrameSourceAudioMeter(source: mockSource)

			#expect(meter.peakHoldTimeframe == CMTime(seconds: 2, preferredTimescale: 1))
		}
	}

	@Test
	func customPeakHoldTimeframeIsRespected() {
		withDependencies {
			$0.date = DateGenerator { now.value }
		} operation: {
			let mockSource = MockFrameSource(hasAudio: true, hasVideo: false)
			let customTimeframe = CMTime(seconds: 5, preferredTimescale: 1)
			let meter = FrameSourceAudioMeter(source: mockSource, peakHoldTimeframe: customTimeframe)

			#expect(meter.peakHoldTimeframe == customTimeframe)
		}
	}

	@Test
	func levelsBecomeStalAfterSourceDisconnects() async throws {
		try await withDependencies {
			$0.date = DateGenerator { now.value }
		} operation: {
			let mockSource = MockFrameSource(hasAudio: true, hasVideo: false)
			// Use a very short peak hold timeframe for testing
			let meter = FrameSourceAudioMeter(
				source: mockSource,
				peakHoldTimeframe: CMTime(seconds: 2, preferredTimescale: 1),
			)

			// Send a frame
			let frame = TestAudioFrame(
				presentationTime: CMTime(value: 1, timescale: 48000),
				numberOfChannels: 2,
			)
			await meter.process(.audio(frame))

			// Levels should be present
			let currentLevels = meter.channelLevelsDB
			let peakLevels = meter.peakLevelsDB
			#expect(currentLevels.count == 2)
			let firstCurrentLevel = try #require(currentLevels.first)
			let firstPeakLevel = try #require(peakLevels.first)
			#expect(firstCurrentLevel != nil)
			#expect(firstPeakLevel != nil)

			// Wait longer than the peak hold timeframe without sending new frames
			// (simulating source disconnect)
			now.withValue { $0 += 3 }

			// Levels should now be nil (stale) since no frames received
			let staleCurrentLevels = meter.channelLevelsDB
			let stalePeakLevels = meter.peakLevelsDB
			#expect(staleCurrentLevels.count == 2)
			let firstStaleCurrentLevel = try #require(staleCurrentLevels.first)
			let firstStalePeakLevel = try #require(stalePeakLevels.first)
			#expect(firstStaleCurrentLevel == nil, "Current level should be nil after source disconnect")
			#expect(firstStalePeakLevel == nil, "Peak level should be nil after source disconnect")
		}
	}
}
