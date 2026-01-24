import Foundation
import Testing
@testable import ISORecorderShared

@Suite("AudioEncodingConfig")
struct AudioEncodingConfigTests {
	@Test func defaultValues() {
		let config = AudioEncodingConfig()

		#expect(config.format == .aac(bitrate: 128_000))
	}

	@Test func roundTripEncoding() throws {
		let configs: [AudioEncodingConfig] = [
			AudioEncodingConfig(format: .aac(bitrate: 256_000)),
			AudioEncodingConfig(format: .pcm),
		]

		let encoder = JSONEncoder()
		let decoder = JSONDecoder()

		for original in configs {
			let data = try encoder.encode(original)
			let decoded = try decoder.decode(AudioEncodingConfig.self, from: data)
			#expect(decoded == original)
		}
	}
}
