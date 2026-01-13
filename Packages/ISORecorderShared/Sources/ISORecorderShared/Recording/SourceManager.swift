@dynamicMemberLookup
public struct SourceManager: Sendable {
	var config: Source

	var frameSource: any FrameSource

	var recorder: StreamSession?

	subscript<T>(dynamicMember keyPath: KeyPath<Source, T>) -> T {
		config[keyPath: keyPath]
	}
}

extension SourceManager: Identifiable {
	public var id: Source.ID {
		config.id
	}
}
