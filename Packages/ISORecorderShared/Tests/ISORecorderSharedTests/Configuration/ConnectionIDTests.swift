import Foundation
import Testing
@testable import ISORecorderShared

@Suite("ConnectionID")
struct ConnectionIDTests {
	@Test func ndiIdentifier() {
		let id = ConnectionID.ndi(name: "Camera 1")
		#expect(id.identifier == "Camera 1")
	}

	@Test func videoDeviceIdentifier() {
		let id = ConnectionID.videoDevice(id: "ABC123")
		#expect(id.identifier == "ABC123")
	}

	@Test func pairedVideoDeviceIdentifiers() {
		let id = ConnectionID.videoDevice(id: "ABC123", audioID: "XYZ789")

		#expect(id.identifier == "ABC123")
		#expect(id.videoDeviceID == "ABC123")
		#expect(id.audioDeviceID == "XYZ789")
	}

	@Test func audioDeviceIdentifier() {
		let id = ConnectionID.audioDevice(id: "XYZ789")
		#expect(id.identifier == "XYZ789")
	}

	@Test func equality() {
		#expect(ConnectionID.ndi(name: "A") == ConnectionID.ndi(name: "A"))
		#expect(ConnectionID.ndi(name: "A") != ConnectionID.ndi(name: "B"))
		#expect(ConnectionID.ndi(name: "A") != ConnectionID.videoDevice(id: "A"))
		#expect(ConnectionID.videoDevice(id: "A") != ConnectionID.videoDevice(id: "A", audioID: "B"))
		#expect(ConnectionID.videoDevice(id: "A", audioID: "B") != ConnectionID.videoDevice(id: "A", audioID: "C"))
	}

	@Test func mediaCapabilities() {
		#expect(ConnectionID.ndi(name: "NDI").hasVideo)
		#expect(ConnectionID.ndi(name: "NDI").hasAudio)

		#expect(ConnectionID.videoDevice(id: "video").hasVideo)
		#expect(!ConnectionID.videoDevice(id: "video").hasAudio)

		#expect(ConnectionID.videoDevice(id: "video", audioID: "audio").hasVideo)
		#expect(ConnectionID.videoDevice(id: "video", audioID: "audio").hasAudio)

		#expect(!ConnectionID.audioDevice(id: "audio").hasVideo)
		#expect(ConnectionID.audioDevice(id: "audio").hasAudio)
	}

	@Test func legacyVideoDeviceDecoding() throws {
		let data = Data(#"{"videoDevice":{"id":"ABC123"}}"#.utf8)

		let decoded = try JSONDecoder().decode(ConnectionID.self, from: data)

		#expect(decoded == .videoDevice(id: "ABC123", audioID: nil))
		let reencoded = try JSONEncoder().encode(decoded)
		let json = try #require(String(data: reencoded, encoding: .utf8))
		#expect(!json.contains("audioID"))
	}

	@Test func pairedVideoDeviceRoundTrip() throws {
		let original = ConnectionID.videoDevice(id: "ABC123", audioID: "XYZ789")

		let data = try JSONEncoder().encode(original)
		let decoded = try JSONDecoder().decode(ConnectionID.self, from: data)

		#expect(decoded == original)
	}
}
