import CoreMedia
import Foundation
import NDI
import Synchronization

typealias NDIFrameRegistrar = @Sendable (
	_ bufferingPolicy: NDIFrameBufferingPolicy,
	_ including: @escaping NDIPlayer.FrameInclusion,
	_ onDroppedFrame: NDIPlayer.DroppedFrameHandler?,
) async -> NDIPlayer.FrameStream

struct NDIFrameSource: BufferedFrameSource {
	@Feature(.ndiAudio) var ndiAudioEnabled

	let id: ConnectionID
	let player: NDIPlayer
	private let deliveryCoordinator: NDIFrameDeliveryCoordinator
	private let sourceClock = FrameSourceClock()
	private let registerFrames: NDIFrameRegistrar
	private let synchronizeRegisteredFrameDelivery: @Sendable () async -> Void

	init(player: NDIPlayer) {
		self.init(
			player: player,
			registerFrames: { bufferingPolicy, including, onDroppedFrame in
				await player.registeredFrames(
					bufferingPolicy: bufferingPolicy,
					including: including,
					onDroppedFrame: onDroppedFrame,
				)
			},
			synchronizeRegisteredFrameDelivery: {
				await player.synchronizeFrameDelivery()
			},
		)
	}

	init(
		player: NDIPlayer,
		registerFrames: @escaping NDIFrameRegistrar,
		synchronizeRegisteredFrameDelivery: @escaping @Sendable () async -> Void,
	) {
		self.id = .ndi(name: player.sourceName)
		self.player = player
		self.deliveryCoordinator = NDIFrameDeliveryCoordinator()
		self.registerFrames = registerFrames
		self.synchronizeRegisteredFrameDelivery = synchronizeRegisteredFrameDelivery
	}

	func frames() async -> any AsyncSequence<FrameDelivery, Never> {
		await frames(bufferingPolicy: .recording, onDrop: nil)
	}

	func frames(
		bufferingPolicy: FrameBufferingPolicy,
		onDrop: FrameSourceDropHandler?,
	) async -> any AsyncSequence<FrameDelivery, Never> {
		let isAudioEnabled = ndiAudioEnabled
		let upstreamDropSequencer = NDIUpstreamDropSequencer()
		let sourceClock = sourceClock
		let upstreamFrames = await registerFrames(
			bufferingPolicy.ndiPolicy,
			{ frame in
				// Observe before buffering so encoder/preview delays do not move the clock.
				switch frame {
				case let .audio(audio):
					sourceClock.observe(CMTime(audio.timecode), media: .audio, at: CMClockGetTime(CMClockGetHostTimeClock()))
				case let .video(video):
					sourceClock.observe(CMTime(video.timecode), media: .video, at: CMClockGetTime(CMClockGetHostTimeClock()))
				default: break
				}
				return upstreamDropSequencer.shouldInclude(
					frame,
					isAudioEnabled: isAudioEnabled,
				)
			},
			{ frame in
				upstreamDropSequencer.recordEviction(
					of: frame,
					isAudioEnabled: isAudioEnabled,
				)
			},
		)
		return deliveryCoordinator.frames(
			from: upstreamFrames,
			bufferingPolicy: bufferingPolicy,
			onDrop: onDrop,
			isAudioEnabled: isAudioEnabled,
			upstreamDropSequencer: upstreamDropSequencer,
			synchronizeUpstreamDelivery: synchronizeRegisteredFrameDelivery,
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

	func presentationTime(forHostTime time: CMTime) -> CMTime? {
		sourceClock.presentationTime(forHostTime: time)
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

private extension FrameBufferingPolicy {
	var ndiPolicy: NDIFrameBufferingPolicy {
		switch self {
		case let .bufferingNewest(limit): .bufferingNewest(limit)
		}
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
		upstreamDropSequencer: NDIUpstreamDropSequencer? = nil,
		synchronizeUpstreamDelivery: @escaping @Sendable () async -> Void = {},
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
				await synchronizeUpstreamDelivery()
				let drops = upstreamDropSequencer?.takeDrops(replacedBy: receivedFrame) ?? []
				guard buffer.yield(frame, upstreamDrops: drops) else { break }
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

final class NDIUpstreamDropSequencer: Sendable {
	private struct State: Sendable {
		var currentIncomingIdentity: NDIReceivedFrameIdentity?
		var dropsByReplacement: [NDIReceivedFrameIdentity: [FrameSourceDrop]] = [:]
	}

	private let state = Mutex(State())

	func shouldInclude(
		_ frame: NDIReceivedFrame,
		isAudioEnabled: Bool,
	) -> Bool {
		guard frame.frame(isAudioEnabled: isAudioEnabled) != nil else { return false }
		let identity = frame.deliveryIdentity
		precondition(identity != nil, "Every included NDI frame must have a delivery identity")
		state.withLock { $0.currentIncomingIdentity = identity }
		return true
	}

	func recordEviction(
		of frame: NDIReceivedFrame,
		isAudioEnabled: Bool,
	) {
		guard let droppedIdentity = frame.deliveryIdentity,
		      let drop = frame.sourceDrop(isAudioEnabled: isAudioEnabled)
		else {
			preconditionFailure("Only included NDI frames can be evicted")
		}
		state.withLock { state in
			guard let replacementIdentity = state.currentIncomingIdentity else {
				preconditionFailure("An NDI eviction must have an incoming replacement")
			}
			var inheritedDrops = state.dropsByReplacement.removeValue(forKey: droppedIdentity) ?? []
			inheritedDrops.append(drop)
			state.dropsByReplacement[replacementIdentity, default: []].append(contentsOf: inheritedDrops)
		}
	}

	func takeDrops(replacedBy frame: NDIReceivedFrame) -> [FrameSourceDrop] {
		guard let identity = frame.deliveryIdentity else { return [] }
		return state.withLock { $0.dropsByReplacement.removeValue(forKey: identity) ?? [] }
	}
}

private enum NDIReceivedFrameIdentity: Hashable, Sendable {
	case video(ObjectIdentifier)
	case audio(ObjectIdentifier)
	case marker(UUID)
}

private extension NDIReceivedFrame {
	var deliveryIdentity: NDIReceivedFrameIdentity? {
		switch self {
		case let .video(frame):
			.video(ObjectIdentifier(frame))
		case let .audio(frame):
			.audio(ObjectIdentifier(frame))
		case let .marker(marker):
			.marker(marker.id)
		default:
			nil
		}
	}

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

	func sourceDrop(isAudioEnabled: Bool) -> FrameSourceDrop? {
		guard let frame = frame(isAudioEnabled: isAudioEnabled) else { return nil }
		return FrameSourceDrop(
			media: frame.sourceDropMedia,
			cause: .subscriberBuffer,
			presentationTime: frame.presentationTime,
			replacementSequence: nil,
		)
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
