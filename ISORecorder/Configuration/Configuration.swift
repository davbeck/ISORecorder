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
	public var proPresenter: ProPresenter = .init()

	public init(
		ndiSourceNames: Set<String> = [],
		proPresenter: ProPresenter = .init()
	) {
		self.ndiSourceNames = ndiSourceNames
		self.proPresenter = proPresenter
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)

		ndiSourceNames = try container.decodeIfPresent(Set<String>.self, forKey: .ndiSourceNames) ?? []
		proPresenter = try container.decodeIfPresent(ProPresenter.self, forKey: .proPresenter) ?? .init()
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
