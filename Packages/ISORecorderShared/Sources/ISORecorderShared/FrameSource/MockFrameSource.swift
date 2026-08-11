import Foundation
import Synchronization

final class MockFrameSource: BufferedFrameSource {
	let id: ConnectionID

	let hasAudio: Bool
	let hasVideo: Bool

	private struct State: Sendable {
		struct Subscription: Sendable {
			var continuation: AsyncStream<Frame>.Continuation
			var onDrop: FrameSourceDropHandler?
		}

		var subscriptions: [UUID: Subscription] = [:]
		var subscriberWaiters: [CheckedContinuation<Void, Never>] = []
		var formatConfigs: [AVDeviceFormatConfig] = []
	}

	private let state: Mutex<State> = .init(.init())

	init(id: ConnectionID = .ndi(name: UUID().uuidString), hasAudio: Bool = true, hasVideo: Bool = true) {
		self.id = id
		self.hasAudio = hasAudio
		self.hasVideo = hasVideo
	}

	func frames() -> any AsyncSequence<Frame, Never> {
		frames(bufferingPolicy: .recording, onDrop: nil)
	}

	func frames(
		bufferingPolicy: FrameBufferingPolicy,
		onDrop: FrameSourceDropHandler?,
	) -> any AsyncSequence<Frame, Never> {
		let id = UUID()
		let (stream, continuation) = AsyncStream<Frame>.makeStream(
			bufferingPolicy: bufferingPolicy.asyncStreamPolicy,
		)

		continuation.onTermination = { _ in
			self.state.withLock {
				$0.subscriptions[id] = nil
			}
		}

		let subscriberWaiters = state.withLock {
			$0.subscriptions[id] = .init(continuation: continuation, onDrop: onDrop)

			let waiters = $0.subscriberWaiters
			$0.subscriberWaiters.removeAll()
			return waiters
		}
		for waiter in subscriberWaiters {
			waiter.resume()
		}

		return stream
	}

	func waitForSubscriber() async {
		if state.withLock({ !$0.subscriptions.isEmpty }) {
			return
		}

		await withCheckedContinuation { waiter in
			let shouldResume = state.withLock { state in
				guard state.subscriptions.isEmpty else { return true }
				state.subscriberWaiters.append(waiter)
				return false
			}

			if shouldResume {
				waiter.resume()
			}
		}
	}

	func finish() {
		let subscriptions = state.withLock { Array($0.subscriptions.values) }
		for subscription in subscriptions {
			subscription.continuation.finish()
		}
	}

	func send(_ frame: Frame) {
		state.withLock {
			for subscription in $0.subscriptions.values {
				if case let .dropped(droppedFrame) = subscription.continuation.yield(frame) {
					subscription.onDrop?(FrameSourceDrop(
						media: droppedFrame.sourceDropMedia,
						cause: .subscriberBuffer,
						presentationTime: droppedFrame.presentationTime,
					))
				}
			}
		}
	}

	func send(drop: FrameSourceDrop) {
		state.withLock {
			for subscription in $0.subscriptions.values {
				subscription.onDrop?(drop)
			}
		}
	}

	func update(formatConfig: AVDeviceFormatConfig) async {
		state.withLock {
			$0.formatConfigs.append(formatConfig)
		}
	}

	var formatConfigs: [AVDeviceFormatConfig] {
		state.withLock { $0.formatConfigs }
	}

	static func audioOnly() -> Self {
		.init(hasVideo: false)
	}
}
