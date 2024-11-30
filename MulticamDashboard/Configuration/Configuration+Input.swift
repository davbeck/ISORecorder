import Foundation

extension Configuration {
	struct Input: Codable, Identifiable, Hashable {
		private(set) var id = UUID()
		var name: String = ""
	}
}

extension Configuration.Input {
	var displayName: String {
		if name.isEmpty {
			"(Unnamed)"
		} else {
			name
		}
	}
}

extension Configuration.Input {
	static func preview(name: String = "Full Stage") -> Self {
		.init(name: name)
	}
}
