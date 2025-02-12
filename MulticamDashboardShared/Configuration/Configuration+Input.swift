import Foundation

public extension Configuration {
	struct Input: Identifiable, Hashable, Sendable {
		public private(set) var id = UUID()
		public var name: String = ""

		public enum Kind: String, Codable, Sendable {
			case ndi
		}

		public var kind: Kind = .ndi

		public var ndiSourceName: String = ""
		
		public var enableISORecording = true
	}
}

extension Configuration.Input: Codable {
	private enum CodingKeys: String, CodingKey {
		case id
		case name
		case kind
		case ndiSourceName
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)

		id = try container.decode(UUID.self, forKey: .id)
		name = try container.decode(String.self, forKey: .name)
		kind = try container.decodeIfPresent(Kind.self, forKey: .kind) ?? .ndi
		ndiSourceName = try container.decodeIfPresent(String.self, forKey: .ndiSourceName) ?? ""
	}
}

public extension Configuration.Input {
	static func preview(name: String = "Full Stage") -> Self {
		.init(name: name)
	}
}
