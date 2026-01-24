import Foundation
import Testing
@testable import ISORecorderShared

@Suite("Configuration Migration")
struct ConfigurationMigrationTests {
	/// Tests migration from build/50 format which used separate arrays for source types
	/// instead of a unified sources array
	@Test func migrationFromBuild50() throws {
		// This JSON represents the format used in build/50:
		// - ndiSourceNames: [String] - NDI source names
		// - videoDeviceIDs: [String] - AVCaptureDevice unique IDs for video
		// - audioDeviceIDs: [String] - AVCaptureDevice unique IDs for audio
		let legacyJSON = """
		{
			"ndiSourceNames": ["NDI Camera 1", "NDI Camera 2"],
			"proPresenter": {
				"host": "127.0.0.1",
				"port": 1025,
				"enabled": true,
				"chopOnItem": true,
				"startAndStopOnCapture": true
			},
			"recordingDirectory": "file:///Users/test/Movies/Recordings"
		}
		"""

		let data = Data(legacyJSON.utf8)
		let decoder = JSONDecoder()
		let config = try decoder.decode(Configuration.self, from: data)

		// NDI sources should be migrated
		#expect(config.sources.count == 2)
		#expect(config.sources[0].connectionType == .ndi(name: "NDI Camera 1"))
		#expect(config.sources[1].connectionType == .ndi(name: "NDI Camera 2"))

		// Other fields should be preserved
		#expect(config.proPresenter.host == "127.0.0.1")
		#expect(config.proPresenter.port == 1025)
		#expect(config.recordingDirectory == URL(string: "file:///Users/test/Movies/Recordings")!)
	}

	@Test func migrationWithAllLegacySourceTypes() throws {
		// Note: videoDeviceIDs and audioDeviceIDs require actual AVCaptureDevice instances
		// to migrate, so they will be filtered out if the devices don't exist.
		// This test verifies the NDI migration works and the structure is preserved.
		let legacyJSON = """
		{
			"ndiSourceNames": ["Studio A", "Studio B"],
			"videoDeviceIDs": ["nonexistent-video-device"],
			"audioDeviceIDs": ["nonexistent-audio-device"],
			"proPresenter": {
				"host": "192.168.1.50",
				"port": 2000
			}
		}
		"""

		let data = Data(legacyJSON.utf8)
		let decoder = JSONDecoder()
		let config = try decoder.decode(Configuration.self, from: data)

		// NDI sources should be migrated (video/audio devices won't exist on test machine)
		#expect(config.sources.count >= 2)
		#expect(config.sources[0].connectionType == .ndi(name: "Studio A"))
		#expect(config.sources[1].connectionType == .ndi(name: "Studio B"))
	}

	@Test func migrationWithEmptyLegacyArrays() throws {
		let legacyJSON = """
		{
			"ndiSourceNames": [],
			"videoDeviceIDs": [],
			"audioDeviceIDs": [],
			"proPresenter": {
				"host": "localhost",
				"port": 1025
			}
		}
		"""

		let data = Data(legacyJSON.utf8)
		let decoder = JSONDecoder()
		let config = try decoder.decode(Configuration.self, from: data)

		#expect(config.sources.isEmpty)
	}

	@Test func newFormatTakesPrecedenceOverLegacy() throws {
		// If both new `sources` array and legacy arrays exist, the new format wins
		// First, encode a real source to get the correct JSON format
		let realSource = Source.ndi("New Format Camera")
		let encoder = JSONEncoder()
		let sourceJSON = try encoder.encode([realSource])
		let sourcesString = String(data: sourceJSON, encoding: .utf8)!

		let mixedJSON = """
		{
			"sources": \(sourcesString),
			"ndiSourceNames": ["Legacy Camera"],
			"proPresenter": {
				"host": "localhost",
				"port": 1025
			}
		}
		"""

		let data = Data(mixedJSON.utf8)
		let decoder = JSONDecoder()
		let config = try decoder.decode(Configuration.self, from: data)

		// New format should take precedence
		#expect(config.sources.count == 1)
		#expect(config.sources[0].connectionType == .ndi(name: "New Format Camera"))
	}

	@Test func legacyFormatDoesNotGetReencoded() throws {
		// After migrating from legacy format, re-encoding should use new format
		let legacyJSON = """
		{
			"ndiSourceNames": ["Camera 1"],
			"proPresenter": {
				"host": "localhost",
				"port": 1025
			}
		}
		"""

		let data = Data(legacyJSON.utf8)
		let decoder = JSONDecoder()
		let config = try decoder.decode(Configuration.self, from: data)

		let encoder = JSONEncoder()
		let reencoded = try encoder.encode(config)
		let reencodedString = String(data: reencoded, encoding: .utf8)!

		// New format should be used
		#expect(reencodedString.contains("\"sources\""))
		// Legacy keys should NOT be in output
		#expect(!reencodedString.contains("\"ndiSourceNames\""))
		#expect(!reencodedString.contains("\"videoDeviceIDs\""))
		#expect(!reencodedString.contains("\"audioDeviceIDs\""))
	}
}
