import Foundation
import Testing
@testable import ISORecorderShared

@Suite("Source")
struct SourceTests {
	@Test func ndiSourceCreation() {
		let source = Source.ndi("Test Camera")

		#expect(source.connectionType == .ndi(name: "Test Camera"))
		#expect(source.customName == "")
		#expect(source.defaultName == "Test Camera")
		#expect(source.name == "Test Camera")
	}

	@Test func ndiSourceWithCustomName() {
		let source = Source.ndi("NDI-12345", customName: "Main Stage")

		#expect(source.connectionType == .ndi(name: "NDI-12345"))
		#expect(source.customName == "Main Stage")
		#expect(source.name == "Main Stage")
	}

	@Test func sourceRoundTripEncoding() throws {
		let original = Source.ndi("Camera 1", customName: "Stage Left")

		let encoder = JSONEncoder()
		let data = try encoder.encode(original)

		let decoder = JSONDecoder()
		let decoded = try decoder.decode(Source.self, from: data)

		#expect(decoded.id == original.id)
		#expect(decoded.connectionType == original.connectionType)
		#expect(decoded.customName == original.customName)
		#expect(decoded.defaultName == original.defaultName)
	}
}
