import CustomDump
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
		expectNoDifference(config.automaticallyDeleteOldRecordings, false)
	}

	@Test func migrationWithAllLegacySourceTypes() throws {
		let legacyJSON = """
		{
			"ndiSourceNames": ["Studio A", "Studio B"],
			"videoDeviceIDs": ["multimedia-device"],
			"audioDeviceIDs": ["multimedia-device", "audio-device"],
			"proPresenter": {
				"host": "192.168.1.50",
				"port": 2000
			}
		}
		"""

		let data = Data(legacyJSON.utf8)
		let decoder = JSONDecoder()
		let resolver: LegacyAVDeviceResolver = { id in
			switch id {
			case "multimedia-device":
				LegacyAVDeviceDescriptor(
					localizedName: "Multimedia Device",
					hasVideo: true,
					hasAudio: true,
				)
			case "audio-device":
				LegacyAVDeviceDescriptor(
					localizedName: "Audio Device",
					hasVideo: false,
					hasAudio: true,
				)
			default:
				nil
			}
		}
		decoder.userInfo[.legacyAVDeviceResolver] = resolver
		let config = try decoder.decode(Configuration.self, from: data)

		#expect(config.sources.count == 4)
		#expect(config.sources[0].connectionType == .ndi(name: "Studio A"))
		#expect(config.sources[1].connectionType == .ndi(name: "Studio B"))
		#expect(
			config.sources[2].connectionType
				== .videoDevice(id: "multimedia-device", audioID: "multimedia-device"),
		)
		#expect(config.sources[3].connectionType == .audioDevice(id: "audio-device"))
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

	@Test func build50SeparateAVEndpointsPairByDefaultName() throws {
		let legacyJSON = """
		{
			"videoDeviceIDs": ["usb-video"],
			"audioDeviceIDs": ["usb-audio"]
		}
		"""
		let decoder = JSONDecoder()
		let resolver: LegacyAVDeviceResolver = { id in
			switch id {
			case "usb-video":
				LegacyAVDeviceDescriptor(
					localizedName: "USB Video",
					hasVideo: true,
					hasAudio: false,
				)
			case "usb-audio":
				LegacyAVDeviceDescriptor(
					localizedName: "USB Digital Audio",
					hasVideo: false,
					hasAudio: true,
				)
			default:
				nil
			}
		}
		decoder.userInfo[.legacyAVDeviceResolver] = resolver

		let configuration = try decoder.decode(
			Configuration.self,
			from: Data(legacyJSON.utf8),
		)

		#expect(configuration.sources.count == 1)
		#expect(
			configuration.sources[0].connectionType
				== .videoDevice(id: "usb-video", audioID: "usb-audio"),
		)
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

	@Test func legacyMultimediaVideoDeviceMigratesEmbeddedAudio() throws {
		let legacyJSON = """
		{
			"sources": [
				{
					"id": "00000000-0000-0000-0000-000000000001",
					"connectionType": {
						"videoDevice": {
							"id": "capture-device"
						}
					},
					"customName": "",
					"defaultName": "Capture Device"
				}
			]
		}
		"""
		let decoder = JSONDecoder()
		let resolver: AVDeviceAudioCapabilityResolver = {
			$0 == "capture-device" ? true : nil
		}
		decoder.userInfo[.avDeviceAudioCapabilityResolver] = resolver

		let configuration = try decoder.decode(Configuration.self, from: Data(legacyJSON.utf8))

		#expect(
			configuration.sources.first?.connectionType
				== .videoDevice(id: "capture-device", audioID: "capture-device"),
		)
	}

	@Test func explicitVideoOnlySelectionDoesNotMigrateEmbeddedAudio() throws {
		let configuredJSON = """
		{
			"sources": [
				{
					"id": "00000000-0000-0000-0000-000000000002",
					"connectionType": {
						"videoDevice": {
							"id": "capture-device"
						}
					},
					"customName": "",
					"defaultName": "Capture Device",
					"avAudioSelectionConfigured": true
				}
			]
		}
		"""
		let decoder = JSONDecoder()
		let resolver: AVDeviceAudioCapabilityResolver = {
			$0 == "capture-device" ? true : nil
		}
		decoder.userInfo[.avDeviceAudioCapabilityResolver] = resolver

		let configuration = try decoder.decode(Configuration.self, from: Data(configuredJSON.utf8))

		#expect(configuration.sources.first?.connectionType == .videoDevice(id: "capture-device"))
	}

	@Test func unresolvedLegacyAudioMigrationRemainsPending() throws {
		let legacyJSON = """
		{
			"sources": [
				{
					"id": "00000000-0000-0000-0000-000000000003",
					"connectionType": {
						"videoDevice": {
							"id": "disconnected-device"
						}
					},
					"customName": "",
					"defaultName": "Disconnected Device"
				}
			]
		}
		"""
		let unavailableDecoder = JSONDecoder()
		let unavailableResolver: AVDeviceAudioCapabilityResolver = {
			_ in nil
		}
		unavailableDecoder.userInfo[.avDeviceAudioCapabilityResolver] = unavailableResolver
		let unresolvedConfiguration = try unavailableDecoder.decode(
			Configuration.self,
			from: Data(legacyJSON.utf8),
		)
		let reencodedData = try JSONEncoder().encode(unresolvedConfiguration)

		let availableDecoder = JSONDecoder()
		let availableResolver: AVDeviceAudioCapabilityResolver = {
			_ in true
		}
		availableDecoder.userInfo[.avDeviceAudioCapabilityResolver] = availableResolver
		let migratedConfiguration = try availableDecoder.decode(Configuration.self, from: reencodedData)

		#expect(
			migratedConfiguration.sources.first?.connectionType
				== .videoDevice(id: "disconnected-device", audioID: "disconnected-device"),
		)
	}

	@Test func legacySeparateAVSourcesPairByDefaultName() throws {
		let videoSourceID = UUID(uuidString: "00000000-0000-0000-0000-000000000004")!
		let videoSource = Source(
			id: videoSourceID,
			connectionType: .videoDevice(id: "usb-video"),
			defaultName: "USB Video",
			audioEncodingConfig: .init(format: .aac(bitrate: 64000)),
		)
		let audioSource = Source(
			connectionType: .audioDevice(id: "usb-audio"),
			defaultName: "USB Digital Audio",
			audioEncodingConfig: .init(format: .pcm),
		)
		let data = try encodedLegacyConfiguration(
			sources: [videoSource, audioSource],
			legacySourceIndices: [0, 1],
		)
		let decoder = JSONDecoder()
		let resolver: AVDeviceAudioCapabilityResolver = { id in
			id == "usb-video" ? false : nil
		}
		decoder.userInfo[.avDeviceAudioCapabilityResolver] = resolver

		let configuration = try decoder.decode(Configuration.self, from: data)

		#expect(configuration.sources.count == 1)
		#expect(configuration.sources[0].id == videoSourceID)
		#expect(
			configuration.sources[0].connectionType
				== .videoDevice(id: "usb-video", audioID: "usb-audio"),
		)
		#expect(configuration.sources[0].defaultName == "USB Video")
		#expect(configuration.sources[0].audioEncodingConfig.format == .pcm)
		#expect(configuration.sources[0].recordingOutputMode == .separateFiles)
	}

	@Test func legacyStandaloneAudioOwnedByEmbeddedVideoIsConsumed() throws {
		let videoSource = Source(
			connectionType: .videoDevice(id: "capture-device"),
			defaultName: "Capture Camera",
		)
		let audioSource = Source(
			connectionType: .audioDevice(id: "capture-device"),
			defaultName: "Unrelated Audio Name",
			audioEncodingConfig: .init(format: .pcm),
		)
		let data = try encodedLegacyConfiguration(
			sources: [videoSource, audioSource],
			legacySourceIndices: [0, 1],
		)
		let decoder = JSONDecoder()
		let resolver: AVDeviceAudioCapabilityResolver = { id in
			id == "capture-device" ? true : nil
		}
		decoder.userInfo[.avDeviceAudioCapabilityResolver] = resolver

		let configuration = try decoder.decode(Configuration.self, from: data)

		#expect(configuration.sources.count == 1)
		#expect(
			configuration.sources[0].connectionType
				== .videoDevice(id: "capture-device", audioID: "capture-device"),
		)
		#expect(configuration.sources[0].audioEncodingConfig.format == .pcm)
	}

	@Test func explicitVideoOnlySourceDoesNotClaimStandaloneAudio() throws {
		let videoSource = Source(
			connectionType: .videoDevice(id: "usb-video"),
			defaultName: "USB Video",
		)
		let audioSource = Source(
			connectionType: .audioDevice(id: "usb-audio"),
			defaultName: "USB Digital Audio",
		)
		let data = try encodedLegacyConfiguration(
			sources: [videoSource, audioSource],
			legacySourceIndices: [1],
		)
		let decoder = JSONDecoder()
		let resolver: AVDeviceAudioCapabilityResolver = { _ in true }
		decoder.userInfo[.avDeviceAudioCapabilityResolver] = resolver

		let configuration = try decoder.decode(Configuration.self, from: data)

		#expect(configuration.sources.count == 2)
		#expect(configuration.sources[0].connectionType == .videoDevice(id: "usb-video"))
		#expect(configuration.sources[1].connectionType == .audioDevice(id: "usb-audio"))
	}

	@Test func pendingLegacyVideoDoesNotClaimExplicitAudioSource() throws {
		let videoSource = Source(
			connectionType: .videoDevice(id: "usb-video"),
			defaultName: "USB Video",
		)
		let audioSource = Source(
			connectionType: .audioDevice(id: "usb-audio"),
			defaultName: "USB Digital Audio",
		)
		let data = try encodedLegacyConfiguration(
			sources: [videoSource, audioSource],
			legacySourceIndices: [0],
		)
		let decoder = JSONDecoder()
		let resolver: AVDeviceAudioCapabilityResolver = { _ in nil }
		decoder.userInfo[.avDeviceAudioCapabilityResolver] = resolver

		let configuration = try decoder.decode(Configuration.self, from: data)

		#expect(configuration.sources.count == 2)
		#expect(configuration.sources[0].connectionType == .videoDevice(id: "usb-video"))
		#expect(configuration.sources[1].connectionType == .audioDevice(id: "usb-audio"))
	}

	@Test func ambiguousLegacyAudioNameMatchesRemainSeparate() throws {
		let sources = [
			Source(
				connectionType: .videoDevice(id: "usb-video"),
				defaultName: "USB Video",
			),
			Source(
				connectionType: .audioDevice(id: "usb-audio-1"),
				defaultName: "USB Audio",
			),
			Source(
				connectionType: .audioDevice(id: "usb-audio-2"),
				defaultName: "USB Digital Audio",
			),
		]
		let data = try encodedLegacyConfiguration(
			sources: sources,
			legacySourceIndices: [0, 1, 2],
		)
		let decoder = JSONDecoder()
		let resolver: AVDeviceAudioCapabilityResolver = { _ in false }
		decoder.userInfo[.avDeviceAudioCapabilityResolver] = resolver

		let configuration = try decoder.decode(Configuration.self, from: data)

		#expect(configuration.sources.count == 3)
		#expect(configuration.sources[0].connectionType == .videoDevice(id: "usb-video"))
		#expect(configuration.sources[1].connectionType == .audioDevice(id: "usb-audio-1"))
		#expect(configuration.sources[2].connectionType == .audioDevice(id: "usb-audio-2"))
	}

	private func encodedLegacyConfiguration(
		sources: [Source],
		legacySourceIndices: Set<Int>,
	) throws -> Data {
		let encoded = try JSONEncoder().encode(Configuration(sources: sources))
		var object = try #require(
			JSONSerialization.jsonObject(with: encoded) as? [String: Any],
		)
		var sourceObjects = try #require(object["sources"] as? [[String: Any]])

		for index in legacySourceIndices {
			sourceObjects[index].removeValue(forKey: "avAudioSelectionConfigured")
		}

		object["sources"] = sourceObjects
		return try JSONSerialization.data(withJSONObject: object)
	}
}
