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

		public init(host: String = ProPresenterClient.defaultHost, port: Int = ProPresenterClient.defaultPort) {
			self.host = host
			self.port = port
		}

		public var url: URL? {
			var components = URLComponents()
			components.scheme = "http"
			components.host = self.host
			components.port = self.port

			return components.url
		}
	}
}
