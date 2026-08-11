import CoreMedia
import Testing
@testable import ISORecorderShared

@Suite("StreamSession health")
struct StreamSessionHealthTests {
	@Test
	func contiguous2997FramesAllowTimestampQuantization() {
		let duration = CMTime(value: 1001, timescale: 30000)
		let firstPresentationTime = CMTime(value: 0, timescale: 10_000_000)
		let secondPresentationTime = CMTime(value: 333_667, timescale: 10_000_000)
		let thirdPresentationTime = CMTime(value: 667_333, timescale: 10_000_000)

		#expect(!StreamSession.hasMediaGap(
			previousPresentationTime: firstPresentationTime,
			previousEndTime: firstPresentationTime + duration,
			nextPresentationTime: secondPresentationTime,
		))
		#expect(!StreamSession.hasMediaGap(
			previousPresentationTime: secondPresentationTime,
			previousEndTime: secondPresentationTime + duration,
			nextPresentationTime: thirdPresentationTime,
		))
	}

	@Test
	func contiguous5994FramesAllowTimestampQuantization() {
		let duration = CMTime(value: 1001, timescale: 60000)
		let firstPresentationTime = CMTime(value: 0, timescale: 10_000_000)
		let secondPresentationTime = CMTime(value: 166_833, timescale: 10_000_000)
		let thirdPresentationTime = CMTime(value: 333_667, timescale: 10_000_000)

		#expect(!StreamSession.hasMediaGap(
			previousPresentationTime: firstPresentationTime,
			previousEndTime: firstPresentationTime + duration,
			nextPresentationTime: secondPresentationTime,
		))
		#expect(!StreamSession.hasMediaGap(
			previousPresentationTime: secondPresentationTime,
			previousEndTime: secondPresentationTime + duration,
			nextPresentationTime: thirdPresentationTime,
		))
	}

	@Test
	func skippedFrameCreatesGap() {
		let duration = CMTime(value: 1001, timescale: 60000)
		let firstPresentationTime = CMTime(value: 0, timescale: 10_000_000)
		let thirdPresentationTime = CMTime(value: 333_667, timescale: 10_000_000)

		#expect(StreamSession.hasMediaGap(
			previousPresentationTime: firstPresentationTime,
			previousEndTime: firstPresentationTime + duration,
			nextPresentationTime: thirdPresentationTime,
		))
	}

	@Test
	func skippedFrameCreatesGapWhenTimestampUsesFrameRateTimescale() {
		let previousEndTime = CMTime(value: 32, timescale: 30)
		let nextPresentationTime = CMTime(value: 33, timescale: 30)

		#expect(StreamSession.hasMediaGap(
			previousPresentationTime: CMTime(value: 31, timescale: 30),
			previousEndTime: previousEndTime,
			nextPresentationTime: nextPresentationTime,
		))
	}

	@Test
	func oneTimestampTickOfQuantizationDoesNotCreateGap() {
		let presentationTime = CMTime(value: 0, timescale: 48000)
		let endTime = CMTime(value: 960, timescale: 48000)
		let nextPresentationTime = CMTime(value: 961, timescale: 48000)

		#expect(!StreamSession.hasMediaGap(
			previousPresentationTime: presentationTime,
			previousEndTime: endTime,
			nextPresentationTime: nextPresentationTime,
		))
	}
}
