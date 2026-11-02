import CoreMedia
import CustomDump
import Testing
@testable import ISORecorderShared

@Suite("Frame source clock")
struct FrameSourceClockTests {
	@Test
	func mapsCameraUptimeToTheHostClock() {
		let clock = FrameSourceClock()
		#expect(clock.presentationTime(forHostTime: time(100)) == nil)
		clock.observe(time(5350), media: .video, at: time(100))
		expectNoDifference(clock.presentationTime(forHostTime: time(101)), time(5351))
		expectNoDifference(clock.presentationTime(forHostTime: time(99)), time(5349))
	}

	@Test
	func preservesAudioVideoOffsetsAndAnOutage() {
		let clock = FrameSourceClock()
		clock.observe(time(5350), media: .video, at: time(100))
		// A later audio delivery belongs 20 ms before the first video frame.
		clock.observe(time(5349.98), media: .audio, at: time(100.01))
		expectNoDifference(clock.presentationTime(forHostTime: time(100)), time(5350))
		// A returning frame can be delayed without recalibrating away missing time.
		clock.observe(time(5390), media: .video, at: time(141))
		expectNoDifference(clock.presentationTime(forHostTime: time(140)), time(5390))
	}

	@Test
	func recalibratesBothTracksAfterCameraRestart() {
		let clock = FrameSourceClock()
		clock.observe(time(5350), media: .video, at: time(100))
		clock.observe(time(5350), media: .audio, at: time(100))
		clock.observe(time(0), media: .video, at: time(105))
		clock.observe(time(0.02), media: .audio, at: time(105.03))
		expectNoDifference(clock.presentationTime(forHostTime: time(106)), time(1))
	}

	private func time(_ seconds: Double) -> CMTime {
		CMTime(seconds: seconds, preferredTimescale: 10_000_000)
	}
}
