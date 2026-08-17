import AVFoundation
import Foundation
import ProPresenter
import Sharing

struct LegacyAVDeviceDescriptor: Sendable {
	let localizedName: String
	let hasVideo: Bool
	let hasAudio: Bool
}

typealias LegacyAVDeviceResolver = @Sendable (String) -> LegacyAVDeviceDescriptor?

extension CodingUserInfoKey {
	static let legacyAVDeviceResolver = CodingUserInfoKey(
		rawValue: "co.davidbeck.ISORecorder.legacyAVDeviceResolver",
	)!
}

private struct AVAudioSelectionMetadata: Decodable {
	let avAudioSelectionConfigured: Bool?
}

public extension SharedKey where Self == FileStorageKey<Configuration>.Default {
	static var configuration: Self {
		Self[.configStorage(name: "config"), default: Configuration()]
	}
}

public struct Configuration: Codable, Equatable, Sendable {
	public var sources: [Source] = []
	public var proPresenter: ProPresenter = .init()

	public static let defaultRecordingDirectoryURL = URL.moviesDirectory.appending(component: "Recordings")
	public var recordingDirectory: URL
	public var recordingVolumeRelativePath: String?
	public var recordingVolumeName: String?
	public var recordingVolumeUUID: UUID?
	public var automaticallyMountRecordingVolume: Bool
	public var automaticallyUnmountRecordingVolume: Bool
	public var automaticallyDeleteOldRecordings: Bool

	public init(
		sources: [Source] = [],
		proPresenter: ProPresenter = .init(),
		recordingDirectory: URL = Configuration.defaultRecordingDirectoryURL,
		recordingVolumeRelativePath: String? = nil,
		recordingVolumeName: String? = nil,
		recordingVolumeUUID: UUID? = nil,
		automaticallyMountRecordingVolume: Bool? = nil,
		automaticallyUnmountRecordingVolume: Bool = false,
		automaticallyDeleteOldRecordings: Bool = false,
	) {
		let inferredVolume = RecordingVolumeIdentity.inferred(from: recordingDirectory)
		self.sources = sources
		self.proPresenter = proPresenter
		self.recordingDirectory = recordingDirectory
		self.recordingVolumeRelativePath = recordingVolumeRelativePath ?? inferredVolume?.relativePath
		self.recordingVolumeName = recordingVolumeName ?? inferredVolume?.name
		self.recordingVolumeUUID = recordingVolumeUUID
		self.automaticallyMountRecordingVolume = automaticallyMountRecordingVolume
			?? recordingDirectory.isMountedBelowVolumesDirectory
		self.automaticallyUnmountRecordingVolume = automaticallyUnmountRecordingVolume
			&& self.automaticallyMountRecordingVolume
		self.automaticallyDeleteOldRecordings = automaticallyDeleteOldRecordings
	}

	private enum CodingKeys: String, CodingKey {
		case sources
		case ndiSourceNames // Legacy
		case videoDeviceIDs // Legacy
		case audioDeviceIDs // Legacy
		case proPresenter
		case recordingDirectory
		case recordingVolumeRelativePath
		case recordingVolumeName
		case recordingVolumeUUID
		case automaticallyMountRecordingVolume
		case automaticallyUnmountRecordingVolume
		case automaticallyDeleteOldRecordings
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)

		proPresenter = try container.decodeIfPresent(ProPresenter.self, forKey: .proPresenter) ?? .init()
		recordingDirectory = try container.decodeIfPresent(URL.self, forKey: .recordingDirectory) ?? Configuration.defaultRecordingDirectoryURL
		let inferredVolume = RecordingVolumeIdentity.inferred(from: recordingDirectory)
		recordingVolumeRelativePath = try container.decodeIfPresent(String.self, forKey: .recordingVolumeRelativePath)
			?? inferredVolume?.relativePath
		recordingVolumeName = try container.decodeIfPresent(String.self, forKey: .recordingVolumeName)
			?? inferredVolume?.name
		recordingVolumeUUID = try container.decodeIfPresent(UUID.self, forKey: .recordingVolumeUUID)
		automaticallyMountRecordingVolume = try container.decodeIfPresent(
			Bool.self,
			forKey: .automaticallyMountRecordingVolume,
		) ?? recordingDirectory.isMountedBelowVolumesDirectory
		let decodedAutomaticallyUnmountRecordingVolume = try container.decodeIfPresent(
			Bool.self,
			forKey: .automaticallyUnmountRecordingVolume,
		) ?? false
		automaticallyUnmountRecordingVolume = automaticallyMountRecordingVolume
			&& decodedAutomaticallyUnmountRecordingVolume
		automaticallyDeleteOldRecordings = try container.decodeIfPresent(Bool.self, forKey: .automaticallyDeleteOldRecordings) ?? false

		// Try to decode new unified sources array first
		if let newSources = try container.decodeIfPresent([Source].self, forKey: .sources) {
			let audioSelectionMetadata = try container.decode(
				[AVAudioSelectionMetadata].self,
				forKey: .sources,
			)
			sources = Self.migratingLegacyAVDevicePairings(
				in: newSources,
				audioSelectionMetadata: audioSelectionMetadata,
			)
		} else {
			// Migration: Convert old format to new
			var migratedSources: [Source] = []
			let resolveAVDevice: LegacyAVDeviceResolver
			if let resolver = decoder.userInfo[.legacyAVDeviceResolver] as? LegacyAVDeviceResolver {
				resolveAVDevice = resolver
			} else {
				resolveAVDevice = { id in
					guard let device = AVCaptureDevice(uniqueID: id) else { return nil }
					return LegacyAVDeviceDescriptor(
						localizedName: device.localizedName,
						hasVideo: device.hasMediaType(.video),
						hasAudio: device.hasMediaType(.audio),
					)
				}
			}

			let ndiNames = try container.decodeIfPresent([String].self, forKey: .ndiSourceNames) ?? []
			migratedSources.append(contentsOf: ndiNames.map { Source.ndi($0) })

			let videoIDs = try container.decodeIfPresent([String].self, forKey: .videoDeviceIDs) ?? []
			let videoDevices: [(id: String, device: LegacyAVDeviceDescriptor)] = videoIDs.compactMap { id in
				guard let device = resolveAVDevice(id), device.hasVideo else { return nil }
				return (id: id, device: device)
			}
			let audioIDs = try container.decodeIfPresent([String].self, forKey: .audioDeviceIDs) ?? []
			let audioDevices: [(id: String, device: LegacyAVDeviceDescriptor)] = audioIDs.compactMap { id in
				guard let device = resolveAVDevice(id), device.hasAudio else { return nil }
				return (id: id, device: device)
			}

			var pairedAudioIDByVideoID: [String: String] = [:]
			var consumedAudioIDs: Set<String> = []

			for videoDevice in videoDevices where videoDevice.device.hasAudio {
				pairedAudioIDByVideoID[videoDevice.id] = videoDevice.id
				consumedAudioIDs.insert(videoDevice.id)
			}

			for videoDevice in videoDevices
				where pairedAudioIDByVideoID[videoDevice.id] == nil
			{
				let sameIDAudioDevices = audioDevices.filter {
					$0.id == videoDevice.id && !consumedAudioIDs.contains($0.id)
				}
				if sameIDAudioDevices.count == 1 {
					pairedAudioIDByVideoID[videoDevice.id] = sameIDAudioDevices[0].id
					consumedAudioIDs.insert(sameIDAudioDevices[0].id)
				}
			}

			let unpairedVideoDevices = videoDevices.filter {
				pairedAudioIDByVideoID[$0.id] == nil
			}
			let availableAudioDevices = audioDevices.filter {
				!consumedAudioIDs.contains($0.id)
			}
			for videoIndex in unpairedVideoDevices.indices {
				guard let audioIndex = AVDeviceNameMatcher.mutuallyUniqueBestMatchIndex(
					forDeviceAt: videoIndex,
					in: unpairedVideoDevices.map(\.device.localizedName),
					among: availableAudioDevices.map(\.device.localizedName),
				) else {
					continue
				}

				let videoID = unpairedVideoDevices[videoIndex].id
				let audioID = availableAudioDevices[audioIndex].id
				pairedAudioIDByVideoID[videoID] = audioID
				consumedAudioIDs.insert(audioID)
			}

			migratedSources.append(contentsOf: videoDevices.map { videoDevice in
				Source(
					connectionType: .videoDevice(
						id: videoDevice.id,
						audioID: pairedAudioIDByVideoID[videoDevice.id],
					),
					defaultName: videoDevice.device.localizedName,
				)
			})
			migratedSources.append(contentsOf: audioDevices.compactMap { audioDevice in
				guard !consumedAudioIDs.contains(audioDevice.id) else { return nil }
				return Source(
					connectionType: .audioDevice(id: audioDevice.id),
					defaultName: audioDevice.device.localizedName,
				)
			})

			sources = migratedSources
		}
	}

	private static func migratingLegacyAVDevicePairings(
		in sources: [Source],
		audioSelectionMetadata: [AVAudioSelectionMetadata],
	) -> [Source] {
		guard sources.count == audioSelectionMetadata.count else { return sources }

		var migratedSources = sources
		var consumedAudioSourceIndices: Set<Int> = []
		let legacyVideoSourceIndices = migratedSources.indices.filter { index in
			guard audioSelectionMetadata[index].avAudioSelectionConfigured != true else {
				return false
			}
			if case .videoDevice = migratedSources[index].connectionType {
				return true
			}
			return false
		}

		func audioDeviceID(at index: Int) -> String? {
			guard case let .audioDevice(id) = migratedSources[index].connectionType else {
				return nil
			}
			return id
		}

		func videoOwners(of audioID: String) -> [Int] {
			migratedSources.indices.filter { index in
				guard case let .videoDevice(_, pairedAudioID) = migratedSources[index].connectionType else {
					return false
				}
				return pairedAudioID == audioID
			}
		}

		func availableAudioSourceIndices(for videoSourceIndex: Int) -> [Int] {
			migratedSources.indices.filter { audioSourceIndex in
				guard
					!consumedAudioSourceIndices.contains(audioSourceIndex),
					audioSelectionMetadata[audioSourceIndex].avAudioSelectionConfigured != true,
					let audioID = audioDeviceID(at: audioSourceIndex)
				else {
					return false
				}

				let owners = videoOwners(of: audioID)
				return owners.isEmpty || owners.allSatisfy { $0 == videoSourceIndex }
			}
		}

		func uniquelyMatchingAudioSourceIndex(
			for videoSourceIndex: Int,
			among audioSourceIndices: [Int],
		) -> Int? {
			let candidateNames = audioSourceIndices.map { migratedSources[$0].defaultName }
			guard let candidateOffset = AVDeviceNameMatcher.bestMatchIndex(
				for: migratedSources[videoSourceIndex].defaultName,
				among: candidateNames,
			) else {
				return nil
			}

			let audioSourceIndex = audioSourceIndices[candidateOffset]
			let unpairedLegacyVideoSourceIndices = legacyVideoSourceIndices.filter { index in
				guard case let .videoDevice(_, audioID) = migratedSources[index].connectionType else {
					return false
				}
				return audioID == nil
			}
			let videoCandidateNames = unpairedLegacyVideoSourceIndices.map {
				migratedSources[$0].defaultName
			}
			guard let videoOffset = AVDeviceNameMatcher.bestMatchIndex(
				for: migratedSources[audioSourceIndex].defaultName,
				among: videoCandidateNames,
			) else {
				return nil
			}

			return unpairedLegacyVideoSourceIndices[videoOffset] == videoSourceIndex
				? audioSourceIndex
				: nil
		}

		for videoSourceIndex in legacyVideoSourceIndices {
			guard case let .videoDevice(videoID, pairedAudioID) = migratedSources[videoSourceIndex].connectionType else {
				continue
			}

			let availableAudioIndices = availableAudioSourceIndices(for: videoSourceIndex)
			let ownedAudioID = pairedAudioID ?? videoID
			let sameIDAudioIndices = availableAudioIndices.filter {
				audioDeviceID(at: $0) == ownedAudioID
			}

			let audioSourceIndex: Int?
			if sameIDAudioIndices.count == 1 {
				audioSourceIndex = sameIDAudioIndices[0]
			} else if pairedAudioID == nil, sameIDAudioIndices.isEmpty {
				audioSourceIndex = uniquelyMatchingAudioSourceIndex(
					for: videoSourceIndex,
					among: availableAudioIndices,
				)
			} else {
				audioSourceIndex = nil
			}

			guard
				let audioSourceIndex,
				let audioID = audioDeviceID(at: audioSourceIndex)
			else {
				continue
			}

			let audioEncodingConfig = migratedSources[audioSourceIndex].audioEncodingConfig
			migratedSources[videoSourceIndex].updateAVDevices(
				videoID: videoID,
				audioID: audioID,
			)
			migratedSources[videoSourceIndex].audioEncodingConfig = audioEncodingConfig
			consumedAudioSourceIndices.insert(audioSourceIndex)
		}

		return migratedSources.enumerated().compactMap { index, source in
			consumedAudioSourceIndices.contains(index) ? nil : source
		}
	}

	public func encode(to encoder: any Encoder) throws {
		var container = encoder.container(keyedBy: CodingKeys.self)
		try container.encode(sources, forKey: .sources)
		try container.encode(proPresenter, forKey: .proPresenter)
		try container.encode(recordingDirectory, forKey: .recordingDirectory)
		try container.encodeIfPresent(recordingVolumeRelativePath, forKey: .recordingVolumeRelativePath)
		try container.encodeIfPresent(recordingVolumeName, forKey: .recordingVolumeName)
		try container.encodeIfPresent(recordingVolumeUUID, forKey: .recordingVolumeUUID)
		try container.encode(automaticallyMountRecordingVolume, forKey: .automaticallyMountRecordingVolume)
		try container.encode(automaticallyUnmountRecordingVolume, forKey: .automaticallyUnmountRecordingVolume)
		try container.encode(automaticallyDeleteOldRecordings, forKey: .automaticallyDeleteOldRecordings)
		// Note: Legacy keys are NOT encoded - new format only
	}

	public struct ProPresenter: Codable, Hashable, Sendable {
		public var host: String
		public var port: Int
		public var enabled: Bool
		public var chopOnItem: Bool
		public var startAndStopOnCapture: Bool

		public init(
			host: String = ProPresenterClient.defaultHost,
			port: Int = ProPresenterClient.defaultPort,
			enabled: Bool = true,
			chopOnItem: Bool = true,
			startAndStopOnCapture: Bool = false,
		) {
			self.host = host
			self.port = port
			self.enabled = enabled
			self.chopOnItem = chopOnItem
			self.startAndStopOnCapture = startAndStopOnCapture
		}

		public var url: URL? {
			let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
			guard enabled, !host.isEmpty, (1 ... 65535).contains(port) else { return nil }

			var components = URLComponents()
			components.scheme = "http"
			components.host = host
			components.port = self.port

			return components.url
		}

		public init(from decoder: any Decoder) throws {
			let container = try decoder.container(keyedBy: CodingKeys.self)

			self.host = try container.decode(String.self, forKey: .host)
			self.port = try container.decode(Int.self, forKey: .port)
			self.enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
			self.chopOnItem = try container.decodeIfPresent(Bool.self, forKey: .chopOnItem) ?? true
			self.startAndStopOnCapture = try container.decodeIfPresent(Bool.self, forKey: .startAndStopOnCapture) ?? false
		}
	}
}
