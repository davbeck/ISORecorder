import Foundation

public extension Configuration {
	struct Output: Codable, Identifiable, Hashable, Sendable {
		public private(set) var id = UUID()
		public var name: String = ""
	}
}

public extension Configuration.Output {
	var displayName: String {
		if name.isEmpty {
			"(Unnamed)"
		} else {
			name
		}
	}
}

public extension Configuration.Output {
	static func preview(name: String = "Main") -> Self {
		.init(name: name)
	}
}
