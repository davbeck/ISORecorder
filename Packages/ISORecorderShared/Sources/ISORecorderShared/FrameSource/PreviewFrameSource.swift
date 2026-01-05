import Foundation

struct PreviewFrameSource: FrameSource {
	// A simple, static identifier and name for previews
	var name: String = "Preview Source"
	var id: String = UUID().uuidString

	var hasAudio: Bool = true
	var hasVideo: Bool = true

	func frames() -> any AsyncSequence<Frame, Never> {
		// An empty sequence suitable for previews. This completes immediately.
		AsyncStream<Frame> { _ in }
	}

	static func audioOnly() -> Self {
		.init(hasVideo: false)
	}
}
