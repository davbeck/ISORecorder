import Foundation

extension Configuration {
	struct Output: Codable, Identifiable, Hashable {
		private(set) var id = UUID()
		var name: String = ""
	}
}

extension Configuration.Output {
	var displayName: String {
		if name.isEmpty {
			"(Unnamed)"
		} else {
			name
		}
	}
}

extension Configuration.Output {
	static func preview(name: String = "Main") -> Self {
		.init(name: name)
	}
}
