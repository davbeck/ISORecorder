import Foundation
import Sharing

extension SharedKey {
	static func configStorage<Value: Codable>(name: String) -> Self where Self == FileStorageKey<Value> {
		let decoder = JSONDecoder()
		decoder.allowsJSON5 = true

		let encoder = JSONEncoder()
		encoder.outputFormatting = [.prettyPrinted]

		return fileStorage(
			.configDirectory
				.appending(component: name)
				.appendingPathExtension(for: .json),
			decoder: decoder,
			encoder: encoder
		)
	}
}

extension URL {
	static let configDirectory: URL = {
		let url = URL
			.homeDirectory
			.appending(component: ".config")
			.appending(component: "MulticamDashboard")

		try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)

		return url
	}()
}
