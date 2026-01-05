import Foundation
import ProPresenter
import Sharing

public extension SharedKey where Self == FileStorageKey<Configuration>.Default {
	static var configuration: Self {
		Self[.configStorage(name: "config"), default: Configuration()]
	}
}

public struct Configuration: Codable, Equatable, Sendable {
	public var ndiSourceNames: Set<String> = []
	public var videoDeviceIDs: Set<String> = []
	public var audioDeviceIDs: Set<String> = []
	public var proPresenter: ProPresenter = .init()

	public static let defaultRecordingDirectoryURL = URL.moviesDirectory.appending(component: "Recordings")
	public var recordingDirectory: URL

	public init(
		ndiSourceNames: Set<String> = [],
		videoDeviceIDs: Set<String> = [],
		audioDeviceIDs: Set<String> = [],
		proPresenter: ProPresenter = .init(),
		recordingDirectory: URL = Configuration.defaultRecordingDirectoryURL
	) {
		self.ndiSourceNames = ndiSourceNames
		self.videoDeviceIDs = videoDeviceIDs
		self.audioDeviceIDs = audioDeviceIDs
		self.proPresenter = proPresenter
		self.recordingDirectory = recordingDirectory
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)

		ndiSourceNames = try container.decodeIfPresent(Set<String>.self, forKey: .ndiSourceNames) ?? []
		videoDeviceIDs = try container.decodeIfPresent(Set<String>.self, forKey: .videoDeviceIDs) ?? []
		audioDeviceIDs = try container.decodeIfPresent(Set<String>.self, forKey: .audioDeviceIDs) ?? []
		proPresenter = try container.decodeIfPresent(ProPresenter.self, forKey: .proPresenter) ?? .init()
		recordingDirectory = try container.decodeIfPresent(URL.self, forKey: .recordingDirectory) ?? Configuration.defaultRecordingDirectoryURL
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
			startAndStopOnCapture: Bool = true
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
