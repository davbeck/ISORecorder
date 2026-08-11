import CoreMedia
import Testing
@testable import ISORecorderShared

@Suite("TestFrameGenerator")
struct TestFrameGeneratorTests {
	@Test func audioBufferDurationMatchesRequestedDuration() throws {
		let frame = TestAudioFrame(
			presentationTime: .zero,
			sampleRate: 48000,
			durationMs: 20,
		)

		let sampleBuffer = try #require(frame.sampleBuffer)
		#expect(sampleBuffer.numSamples == 960)
		#expect(sampleBuffer.outputDuration == CMTime(value: 20, timescale: 1000))
	}
}
