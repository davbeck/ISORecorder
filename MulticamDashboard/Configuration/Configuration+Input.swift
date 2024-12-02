import Foundation

extension Configuration {
	struct Input: Identifiable, Hashable {
		private(set) var id = UUID()
		var name: String = ""

		enum Kind: String, Codable {
			case ndi
		}

		var kind: Kind = .ndi

		var ndiSourceName: String = ""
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

extension Configuration.Input: Codable {
	private enum CodingKeys: String, CodingKey {
		case id
		case name
		case kind
		case ndiSourceName
	}
	
	init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		
		id = try container.decode(UUID.self, forKey: .id)
		name = try container.decode(String.self, forKey: .name)
		kind = try container.decodeIfPresent(Kind.self, forKey: .kind) ?? .ndi
		ndiSourceName = try container.decodeIfPresent(String.self, forKey: .ndiSourceName) ?? ""
	}
}

extension Configuration.Input {
	static func preview(name: String = "Full Stage") -> Self {
		.init(name: name)
	}
}
