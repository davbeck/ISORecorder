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

	@Test func audioDeviceIdentifier() {
		let id = ConnectionID.audioDevice(id: "XYZ789")
		#expect(id.identifier == "XYZ789")
	}

	@Test func equality() {
		#expect(ConnectionID.ndi(name: "A") == ConnectionID.ndi(name: "A"))
		#expect(ConnectionID.ndi(name: "A") != ConnectionID.ndi(name: "B"))
		#expect(ConnectionID.ndi(name: "A") != ConnectionID.videoDevice(id: "A"))
	}
}
