import AVFoundation
import Testing
import VideoToolbox
@testable import ISORecorderShared

@Suite("Video output settings")
struct VideoOutputSettingsTests {
	@Test func configuresRealtimeH264Encoding() throws {
		let settings = videoOutputSettings(
			size: CGSize(width: 1920, height: 1080),
			expectedFrameRate: 60,
			encodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantHigh),
		)
		let properties = try #require(settings[AVVideoCompressionPropertiesKey] as? [CFString: Any])

		#expect(properties[kVTCompressionPropertyKey_RealTime] as? Bool == true)
		#expect(properties[kVTCompressionPropertyKey_ExpectedFrameRate] as? Double == 60)
		#expect(properties[kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality] as? Bool == true)
		#expect(properties[kVTCompressionPropertyKey_AllowFrameReordering] as? Bool == false)
	}

	@Test func omitsUnknownExpectedFrameRate() throws {
		let settings = videoOutputSettings(
			size: CGSize(width: 1920, height: 1080),
			expectedFrameRate: nil,
			encodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantHigh),
		)
		let properties = try #require(settings[AVVideoCompressionPropertiesKey] as? [CFString: Any])

		#expect(properties[kVTCompressionPropertyKey_ExpectedFrameRate] == nil)
	}
}
