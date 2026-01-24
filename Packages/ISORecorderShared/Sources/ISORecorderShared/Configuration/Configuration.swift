import AVFoundation
import Foundation
import ProPresenter
import Sharing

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

	public init(
		sources: [Source] = [],
		proPresenter: ProPresenter = .init(),
		recordingDirectory: URL = Configuration.defaultRecordingDirectoryURL,
	) {
		self.sources = sources
		self.proPresenter = proPresenter
		self.recordingDirectory = recordingDirectory
	}

	private enum CodingKeys: String, CodingKey {
		case sources
		case ndiSourceNames // Legacy
		case videoDeviceIDs // Legacy
		case audioDeviceIDs // Legacy
		case proPresenter
		case recordingDirectory
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)

		proPresenter = try container.decodeIfPresent(ProPresenter.self, forKey: .proPresenter) ?? .init()
		recordingDirectory = try container.decodeIfPresent(URL.self, forKey: .recordingDirectory) ?? Configuration.defaultRecordingDirectoryURL

		// Try to decode new unified sources array first
		if let newSources = try container.decodeIfPresent([Source].self, forKey: .sources) {
			sources = newSources
		} else {
			// Migration: Convert old format to new
			var migratedSources: [Source] = []

			let ndiNames = try container.decodeIfPresent([String].self, forKey: .ndiSourceNames) ?? []
			migratedSources.append(contentsOf: ndiNames.map { Source.ndi($0) })

			let videoIDs = try container.decodeIfPresent([String].self, forKey: .videoDeviceIDs) ?? []
			migratedSources.append(contentsOf: videoIDs.compactMap { AVCaptureDevice(uniqueID: $0) }.map { Source.videoDevice($0) })

			let audioIDs = try container.decodeIfPresent([String].self, forKey: .audioDeviceIDs) ?? []
			migratedSources.append(contentsOf: audioIDs.compactMap { AVCaptureDevice(uniqueID: $0) }.map { Source.audioDevice($0) })

			sources = migratedSources
		}
	}

	public func encode(to encoder: any Encoder) throws {
		var container = encoder.container(keyedBy: CodingKeys.self)
		try container.encode(sources, forKey: .sources)
		try container.encode(proPresenter, forKey: .proPresenter)
		try container.encode(recordingDirectory, forKey: .recordingDirectory)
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
			startAndStopOnCapture: Bool = true,
		) {
			self.host = host
			self.port = port
			self.enabled = enabled
			self.chopOnItem = chopOnItem
			self.startAndStopOnCapture = startAndStopOnCapture
		}

		public var url: URL? {
			guard enabled else { return nil }

			var components = URLComponents()
			components.scheme = "http"
			components.host = self.host
			components.port = self.port

			return components.url
		}

		public init(from decoder: any Decoder) throws {
			let container = try decoder.container(keyedBy: CodingKeys.self)

			self.host = try container.decode(String.self, forKey: .host)
			self.port = try container.decode(Int.self, forKey: .port)
			self.enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
			self.chopOnItem = try container.decodeIfPresent(Bool.self, forKey: .chopOnItem) ?? true
			self.startAndStopOnCapture = try container.decodeIfPresent(Bool.self, forKey: .startAndStopOnCapture) ?? true
		}
	}
}
