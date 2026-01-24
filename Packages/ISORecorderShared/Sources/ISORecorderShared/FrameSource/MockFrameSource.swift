import Foundation
import Synchronization

final class MockFrameSource: FrameSource {
	let id: ConnectionID

	let hasAudio: Bool
	let hasVideo: Bool

	private struct State: Sendable {
		var lastVideoFrame: Frame? = nil
		var continuations: [UUID: AsyncStream<Frame>.Continuation] = [:]
	}

	private let state: Mutex<State> = .init(.init())

	init(id: ConnectionID = .ndi(name: UUID().uuidString), hasAudio: Bool = true, hasVideo: Bool = true) {
		self.id = id
		self.hasAudio = hasAudio
		self.hasVideo = hasVideo
	}

	func frames() -> any AsyncSequence<Frame, Never> {
		let id = UUID()
		let (stream, continuation) = AsyncStream<Frame>.makeStream()

		state.withLock {
			$0.continuations[id] = continuation

			if let lastVideoFrame = $0.lastVideoFrame {
				continuation.yield(lastVideoFrame)
			}
		}

		continuation.onTermination = { _ in
			self.state.withLock {
				$0.continuations[id] = nil
			}
		}

		return stream
	}

	func send(_ frame: Frame) {
		state.withLock {
			switch frame {
			case .video:
				$0.lastVideoFrame = frame
			case .audio:
				break
			}

			for continuation in $0.continuations.values {
				continuation.yield(frame)
			}
		}
	}

	static func audioOnly() -> Self {
		.init(hasVideo: false)
	}
}
