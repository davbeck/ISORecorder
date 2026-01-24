import Foundation
import Testing
@testable import ISORecorderShared

@Suite("VideoEncodingConfig")
struct VideoEncodingConfigTests {
	@Test func defaultValues() {
		let config = VideoEncodingConfig()

		#expect(config.codec == .h264)
		#expect(config.quality == .constantHigh)
		#expect(config.maxKeyFrameInterval == nil)
	}

	@Test func codecIsProRes() {
		#expect(VideoEncodingConfig.Codec.h264.isProRes == false)
		#expect(VideoEncodingConfig.Codec.hevc.isProRes == false)
		#expect(VideoEncodingConfig.Codec.hevcWithAlpha.isProRes == false)
		#expect(VideoEncodingConfig.Codec.proRes422.isProRes == true)
		#expect(VideoEncodingConfig.Codec.proRes4444.isProRes == true)
		#expect(VideoEncodingConfig.Codec.proRes422HQ.isProRes == true)
		#expect(VideoEncodingConfig.Codec.proRes422LT.isProRes == true)
		#expect(VideoEncodingConfig.Codec.proRes422Proxy.isProRes == true)
		#expect(VideoEncodingConfig.Codec.appleProRes4444XQ.isProRes == true)
	}

	@Test func qualityBitrate() {
		#expect(VideoEncodingConfig.Quality.constantLow.bitrate == nil)
		#expect(VideoEncodingConfig.Quality.constantMedium.bitrate == nil)
		#expect(VideoEncodingConfig.Quality.constantHigh.bitrate == nil)
		#expect(VideoEncodingConfig.Quality.lossless.bitrate == nil)
		#expect(VideoEncodingConfig.Quality.average(bitrate: 5_000_000).bitrate == 5_000_000)
	}
}
