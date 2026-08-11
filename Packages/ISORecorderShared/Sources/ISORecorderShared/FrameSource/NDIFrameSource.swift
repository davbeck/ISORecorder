import CoreMedia
import Foundation
import NDI
import Synchronization

struct NDIFrameSource: BufferedFrameSource {
	@Feature(.ndiAudio) var ndiAudioEnabled

	let id: ConnectionID
	let player: NDIPlayer
	private let deliveryCoordinator: NDIFrameDeliveryCoordinator

	init(player: NDIPlayer) {
		self.id = .ndi(name: player.sourceName)
		self.player = player
		self.deliveryCoordinator = NDIFrameDeliveryCoordinator()
	}

	func frames() async -> any AsyncSequence<FrameDelivery, Never> {
		await frames(bufferingPolicy: .recording, onDrop: nil)
	}

	func frames(
		bufferingPolicy: FrameBufferingPolicy,
		onDrop: FrameSourceDropHandler?,
	) async -> any AsyncSequence<FrameDelivery, Never> {
		let isAudioEnabled = ndiAudioEnabled
		let upstreamFrames = await player.registeredFrames(
			// This bridge only sequences and forwards frames, so keeping its input
			// unbounded prevents an upstream eviction from losing a boundary before
			// the application can order it. The returned subscriber stream remains
			// bounded according to the caller's policy.
			bufferingPolicy: .unbounded,
			including: { frame in
				switch frame {
				case .video, .marker:
					true
				case .audio:
					isAudioEnabled
				default:
					false
				}
			},
		)
		return deliveryCoordinator.frames(
			from: upstreamFrames,
			bufferingPolicy: bufferingPolicy,
			onDrop: onDrop,
			isAudioEnabled: isAudioEnabled,
		)
	}

	func enqueueBoundary(id: UUID) async -> Bool {
		guard deliveryCoordinator.hasSubscriptions else { return false }
		await player.yieldMarker(NDIFrameMarker(id: id))
		return true
	}

	func synchronizeFrameDelivery() async {
		await player.synchronizeFrameDelivery()
		deliveryCoordinator.synchronizeDelivery()
	}

	var sourceName: String {
		player.sourceName
	}

	var connectionType: ConnectionID {
		.ndi(name: player.sourceName)
	}

	var hasAudio: Bool {
		ndiAudioEnabled
	}

	var hasVideo: Bool {
		true
	}
}

final class NDIFrameDeliveryCoordinator: @unchecked Sendable {
	private struct Subscription: Sendable {
		var buffer: FrameDeliveryBuffer
		var task: Task<Void, Never>?
	}

	private let state = Mutex<[UUID: Subscription]>([:])

	deinit {
		let subscriptions = state.withLock { state in
			let subscriptions = Array(state.values)
			state.removeAll()
			return subscriptions
		}
		for subscription in subscriptions {
			subscription.task?.cancel()
			subscription.buffer.finish()
		}
	}

	var hasSubscriptions: Bool {
		state.withLock { !$0.isEmpty }
	}

	func frames(
		from upstreamFrames: NDIPlayer.FrameStream,
		bufferingPolicy: FrameBufferingPolicy,
		onDrop: FrameSourceDropHandler?,
		isAudioEnabled: Bool,
	) -> AsyncStream<FrameDelivery> {
		let id = UUID()
		let buffer = FrameDeliveryBuffer(
			bufferingPolicy: bufferingPolicy,
			onDrop: onDrop,
			onTermination: { [weak self] _ in
				self?.removeSubscription(id: id)
			},
		)
		state.withLock {
			$0[id] = Subscription(buffer: buffer)
		}

		let task = Task.detached(priority: .high) { [weak self, buffer] in
			for await receivedFrame in upstreamFrames {
				guard let frame = receivedFrame.frame(isAudioEnabled: isAudioEnabled) else { continue }
				guard buffer.yield(frame) else { break }
			}
			buffer.finish()
			self?.removeSubscription(id: id, cancelTask: false)
		}
		let shouldCancelTask = state.withLock { state in
			guard var subscription = state[id] else { return true }
			subscription.task = task
			state[id] = subscription
			return false
		}
		if shouldCancelTask {
			task.cancel()
		}

		return buffer.stream
	}

	func synchronizeDelivery() {
		let buffers = state.withLock { $0.values.map(\.buffer) }
		for buffer in buffers {
			buffer.synchronizeDelivery()
		}
	}

	private func removeSubscription(id: UUID, cancelTask: Bool = true) {
		let subscription = state.withLock { $0.removeValue(forKey: id) }
		if cancelTask {
			subscription?.task?.cancel()
		}
	}
}

private extension NDIReceivedFrame {
	func frame(isAudioEnabled: Bool) -> Frame? {
		switch self {
		case let .video(frame):
			.video(frame)
		case let .audio(frame) where isAudioEnabled:
			.audio(frame)
		case let .marker(marker):
			.boundary(marker.id)
		default:
			nil
		}
	}
}

extension NDIReceivedVideoFrame: VideoFrame {
	public var presentationTime: CMTime {
		presentationTime()
	}
}

extension NDIReceivedAudioFrame: AudioFrame {
	public var sampleBuffer: CMSampleBuffer? {
		do {
			return try self.sampleBuffer(in: nil, interleaved: true)
		} catch {
			log.error("Failed to create audio sample buffer from NDI frame: \(error)")
			return nil
		}
	}
}
