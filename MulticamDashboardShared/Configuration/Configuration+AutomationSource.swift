import Foundation
import ProPresenter

public extension Configuration {
	struct AutomationSource: Codable, Identifiable, Hashable, Sendable {
		public private(set) var id = UUID()

		public var host = ProPresenterClient.defaultBaseURL.host ?? "localhost"
		public var port: Int = ProPresenterClient.defaultBaseURL.port ?? 1025

		public var url: URL? {
			var components = URLComponents()
			components.scheme = "http"
			components.host = self.host
			components.port = self.port

			return components.url
		}
	}
}

public extension Configuration.AutomationSource {
	static func preview() -> Configuration.AutomationSource {
		.init()
	}
}
