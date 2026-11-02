import CoreMedia
import Foundation
import Synchronization

final class MockFrameSource: BufferedFrameSource {
	let id: ConnectionID

	let hasAudio: Bool
	let hasVideo: Bool
	private let sourcePresentationTime: @Sendable (CMTime) -> CMTime?

	private struct State: Sendable {
		struct Subscription: Sendable {
			var buffer: FrameDeliveryBuffer
		}

		var subscriptions: [UUID: Subscription] = [:]
		var subscriberWaiters: [CheckedContinuation<Void, Never>] = []
		var formatConfigs: [AVDeviceFormatConfig] = []
	}

	private let state: Mutex<State> = .init(.init())

	init(id: ConnectionID = .ndi(name: UUID().uuidString), hasAudio: Bool = true, hasVideo: Bool = true, presentationTime: @escaping @Sendable (CMTime) -> CMTime? = { _ in nil }) {
		self.id = id
		self.hasAudio = hasAudio
		self.hasVideo = hasVideo
		self.sourcePresentationTime = presentationTime
	}

	func presentationTime(forHostTime time: CMTime) -> CMTime? {
		sourcePresentationTime(time)
	}

	func frames() async -> any AsyncSequence<FrameDelivery, Never> {
		await frames(bufferingPolicy: .recording, onDrop: nil)
	}

	func frames(
		bufferingPolicy: FrameBufferingPolicy,
		onDrop: FrameSourceDropHandler?,
	) async -> any AsyncSequence<FrameDelivery, Never> {
		let id = UUID()
		let buffer = FrameDeliveryBuffer(
			bufferingPolicy: bufferingPolicy,
			onDrop: onDrop,
			onTermination: { _ in
				self.state.withLock {
					$0.subscriptions[id] = nil
				}
			},
		)

		let subscriberWaiters = state.withLock {
			$0.subscriptions[id] = .init(buffer: buffer)

			let waiters = $0.subscriberWaiters
			$0.subscriberWaiters.removeAll()
			return waiters
		}
		for waiter in subscriberWaiters {
			waiter.resume()
		}

		return buffer.stream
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
		let subscriptions = state.withLock { state in
			let subscriptions = Array(state.subscriptions.values)
			state.subscriptions.removeAll()
			return subscriptions
		}
		for subscription in subscriptions {
			subscription.buffer.finish()
		}
	}

	func send(_ frame: Frame) {
		let subscriptions = state.withLock { Array($0.subscriptions.values) }
		for subscription in subscriptions {
			subscription.buffer.yield(frame)
		}
	}

	func send(drop: FrameSourceDrop) {
		let subscriptions = state.withLock { Array($0.subscriptions.values) }
		for subscription in subscriptions {
			subscription.buffer.report(drop)
		}
	}

	func enqueueBoundary(id: UUID) async -> Bool {
		let subscriptions = state.withLock { Array($0.subscriptions.values) }
		return subscriptions.reduce(into: false) { delivered, subscription in
			if subscription.buffer.yield(.boundary(id)) {
				delivered = true
			}
		}
	}

	func synchronizeFrameDelivery() async {
		let subscriptions = state.withLock { Array($0.subscriptions.values) }
		for subscription in subscriptions {
			subscription.buffer.synchronizeDelivery()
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
