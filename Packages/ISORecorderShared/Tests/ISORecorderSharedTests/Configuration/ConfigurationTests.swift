import CustomDump
import Foundation
import Testing
@testable import ISORecorderShared

@Suite("Configuration")
struct ConfigurationTests {
	@Test func defaultValues() {
		let config = Configuration()

		#expect(config.sources.isEmpty)
		#expect(config.proPresenter.host == "localhost")
		#expect(config.proPresenter.port == 50001)
		#expect(config.proPresenter.enabled == true)
		#expect(config.proPresenter.chopOnItem == true)
		#expect(config.proPresenter.startAndStopOnCapture == false)
		#expect(config.recordingDirectory == Configuration.defaultRecordingDirectoryURL)
		expectNoDifference(config.automaticallyDeleteOldRecordings, false)
	}

	@Test func roundTripEncoding() throws {
		var config = Configuration()
		config.sources = [
			.ndi("Camera 1"),
			.ndi("Camera 2", customName: "Main Stage"),
		]
		config.proPresenter.host = "192.168.1.100"
		config.proPresenter.port = 8080
		config.proPresenter.enabled = false
		config.proPresenter.chopOnItem = false
		config.proPresenter.startAndStopOnCapture = false
		config.recordingDirectory = URL(filePath: "/tmp/recordings")
		config.automaticallyDeleteOldRecordings = true

		let encoder = JSONEncoder()
		let data = try encoder.encode(config)

		let decoder = JSONDecoder()
		let decoded = try decoder.decode(Configuration.self, from: data)

		#expect(decoded.sources.count == 2)
		#expect(decoded.sources[0].connectionType == .ndi(name: "Camera 1"))
		#expect(decoded.sources[1].connectionType == .ndi(name: "Camera 2"))
		#expect(decoded.sources[1].customName == "Main Stage")
		#expect(decoded.proPresenter.host == "192.168.1.100")
		#expect(decoded.proPresenter.port == 8080)
		#expect(decoded.proPresenter.enabled == false)
		#expect(decoded.proPresenter.chopOnItem == false)
		#expect(decoded.proPresenter.startAndStopOnCapture == false)
		#expect(decoded.recordingDirectory == URL(filePath: "/tmp/recordings"))
		expectNoDifference(decoded.automaticallyDeleteOldRecordings, true)
	}

	@Test func decodingWithMissingOptionalFields() throws {
		// Minimal JSON with just required fields
		let json = """
		{
			"sources": [],
			"proPresenter": {
				"host": "localhost",
				"port": 1025
			}
		}
		"""

		let data = Data(json.utf8)
		let decoder = JSONDecoder()
		let config = try decoder.decode(Configuration.self, from: data)

		#expect(config.sources.isEmpty)
		#expect(config.proPresenter.enabled == true)
		#expect(config.proPresenter.chopOnItem == true)
		#expect(config.proPresenter.startAndStopOnCapture == false)
		#expect(config.recordingDirectory == Configuration.defaultRecordingDirectoryURL)
		expectNoDifference(config.automaticallyDeleteOldRecordings, false)
	}

	@Test func decodingEmptyObject() throws {
		let json = "{}"

		let data = Data(json.utf8)
		let decoder = JSONDecoder()
		let config = try decoder.decode(Configuration.self, from: data)

		#expect(config.sources.isEmpty)
		#expect(config.recordingDirectory == Configuration.defaultRecordingDirectoryURL)
		expectNoDifference(config.automaticallyDeleteOldRecordings, false)
	}
}
