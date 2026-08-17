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
		expectNoDifference(config.recordingVolumeRelativePath, nil)
		expectNoDifference(config.recordingVolumeName, nil)
		expectNoDifference(config.recordingVolumeUUID, nil)
		expectNoDifference(config.automaticallyMountRecordingVolume, false)
		expectNoDifference(config.automaticallyUnmountRecordingVolume, false)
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
		config.recordingDirectory = URL(filePath: "/Volumes/Recordings/ISO")
		config.recordingVolumeRelativePath = "ISO"
		config.recordingVolumeName = "Recordings"
		config.recordingVolumeUUID = UUID(uuidString: "E3D913B8-C793-41DC-AD85-50C6EEDC2B84")
		config.automaticallyMountRecordingVolume = true
		config.automaticallyUnmountRecordingVolume = true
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
		#expect(decoded.recordingDirectory == URL(filePath: "/Volumes/Recordings/ISO"))
		expectNoDifference(decoded.recordingVolumeRelativePath, "ISO")
		expectNoDifference(decoded.recordingVolumeName, "Recordings")
		expectNoDifference(
			decoded.recordingVolumeUUID,
			UUID(uuidString: "E3D913B8-C793-41DC-AD85-50C6EEDC2B84"),
		)
		expectNoDifference(decoded.automaticallyMountRecordingVolume, true)
		expectNoDifference(decoded.automaticallyUnmountRecordingVolume, true)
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
		expectNoDifference(config.automaticallyMountRecordingVolume, false)
		expectNoDifference(config.automaticallyUnmountRecordingVolume, false)
		expectNoDifference(config.automaticallyDeleteOldRecordings, false)
	}

	@Test func decodingEmptyObject() throws {
		let json = "{}"

		let data = Data(json.utf8)
		let decoder = JSONDecoder()
		let config = try decoder.decode(Configuration.self, from: data)

		#expect(config.sources.isEmpty)
		#expect(config.recordingDirectory == Configuration.defaultRecordingDirectoryURL)
		expectNoDifference(config.automaticallyMountRecordingVolume, false)
		expectNoDifference(config.automaticallyUnmountRecordingVolume, false)
		expectNoDifference(config.automaticallyDeleteOldRecordings, false)
	}

	@Test func externalRecordingDirectoryDefaultsToAutomaticMounting() throws {
		let json = """
		{
			"sources": [],
			"recordingDirectory": "file:///Volumes/Recordings/ISO"
		}
		"""

		let config = try JSONDecoder().decode(Configuration.self, from: Data(json.utf8))

		expectNoDifference(config.recordingVolumeRelativePath, "ISO")
		expectNoDifference(config.recordingVolumeName, "Recordings")
		expectNoDifference(config.recordingVolumeUUID, nil)
		expectNoDifference(config.automaticallyMountRecordingVolume, true)
		expectNoDifference(config.automaticallyUnmountRecordingVolume, false)
	}

	@Test func externalRecordingDirectoryInitializerInfersVolumeLocation() {
		let config = Configuration(
			recordingDirectory: URL(filePath: "/Volumes/Recordings/ISO"),
		)

		expectNoDifference(config.recordingVolumeRelativePath, "ISO")
		expectNoDifference(config.recordingVolumeName, "Recordings")
		expectNoDifference(config.recordingVolumeUUID, nil)
		expectNoDifference(config.automaticallyMountRecordingVolume, true)
		expectNoDifference(config.automaticallyUnmountRecordingVolume, false)
	}

	@Test func automaticUnmountingIsDisabledWhenAutomaticMountingIsDisabled() throws {
		let json = """
		{
			"sources": [],
			"recordingDirectory": "file:///Volumes/Recordings/ISO",
			"automaticallyMountRecordingVolume": false,
			"automaticallyUnmountRecordingVolume": true
		}
		"""

		let config = try JSONDecoder().decode(Configuration.self, from: Data(json.utf8))

		expectNoDifference(config.automaticallyMountRecordingVolume, false)
		expectNoDifference(config.automaticallyUnmountRecordingVolume, false)
	}
}
