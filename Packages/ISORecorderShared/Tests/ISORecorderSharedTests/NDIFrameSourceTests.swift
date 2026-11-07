import CustomDump
import Foundation
import NDI
import Synchronization
import Testing
@testable import ISORecorderShared

@Suite("NDIFrameSource")
struct NDIFrameSourceTests {
	@Test
	func upstreamBridgeKeepsOnlyNewestFrameAndReportsEvictions() async throws {
		let firstID = UUID()
		let secondID = UUID()
		let thirdID = UUID()
		let receivedPolicies = Mutex<[NDIFrameBufferingPolicy]>([])
		let source = NDIFrameSource(
			player: NDIPlayer(name: "Test"),
			registerFrames: { bufferingPolicy, including, onDroppedFrame in
				receivedPolicies.withLock { $0.append(bufferingPolicy) }
				let (stream, continuation) = AsyncStream<NDIReceivedFrame>.makeStream(
					bufferingPolicy: bufferingPolicy.asyncStreamPolicy,
				)
				for frame in [firstID, secondID, thirdID].map({
					NDIReceivedFrame.marker(NDIFrameMarker(id: $0))
				}) where including(frame) {
					if case let .dropped(droppedFrame) = continuation.yield(frame) {
						onDroppedFrame?(droppedFrame)
					}
				}
				continuation.finish()
				return stream
			},
			synchronizeRegisteredFrameDelivery: {},
		)
		let drops = Mutex<[FrameSourceDrop]>([])

		let frames = await source.frames(
			bufferingPolicy: .lowLatency,
			onDrop: { drop in
				drops.withLock { $0.append(drop) }
			},
		)
		var frameIterator = frames.makeAsyncIterator()
		let delivery = try #require(await frameIterator.next())
		guard case let .boundary(receivedID) = delivery.frame else {
			Issue.record("Expected the newest boundary")
			return
		}

		expectNoDifference(receivedPolicies.withLock { $0 }, [.lowLatency])
		expectNoDifference(delivery.sequence, 1)
		expectNoDifference(receivedID, thirdID)
		expectNoDifference(drops.withLock { $0 }, [
			FrameSourceDrop(
				media: .boundary(firstID),
				cause: .subscriberBuffer,
				presentationTime: nil,
				replacementSequence: 1,
			),
			FrameSourceDrop(
				media: .boundary(secondID),
				cause: .subscriberBuffer,
				presentationTime: nil,
				replacementSequence: 1,
			),
		])
	}

	@Test
	func recordingBridgePreservesQueuedBoundaries() async throws {
		let ids = [UUID(), UUID(), UUID()]
		let policies = Mutex<[NDIFrameBufferingPolicy]>([])
		let source = NDIFrameSource(
			player: NDIPlayer(name: "Recording"),
			registerFrames: { policy, including, onDroppedFrame in
				policies.withLock { $0.append(policy) }
				let (stream, continuation) = AsyncStream<NDIReceivedFrame>.makeStream(bufferingPolicy: policy.asyncStreamPolicy)
				for id in ids {
					let frame = NDIReceivedFrame.marker(NDIFrameMarker(id: id))
					if including(frame), case let .dropped(dropped) = continuation.yield(frame) {
						onDroppedFrame?(dropped)
					}
				}
				continuation.finish()
				return stream
			},
			synchronizeRegisteredFrameDelivery: {},
		)
		let frames = await source.frames(bufferingPolicy: .recording, onDrop: nil)
		var received: [UUID] = []
		for await delivery in frames {
			if case let .boundary(id) = delivery.frame { received.append(id) }
		}
		expectNoDifference(policies.withLock { $0 }, [.bufferingNewest(240)])
		expectNoDifference(received, ids)
	}

	@Test
	func laterUpstreamDropUsesItsActualReplacementSequence() async throws {
		let firstID = UUID()
		let droppedID = UUID()
		let replacementID = UUID()
		let upstream = NDIFrameTestUpstream()
		let synchronizationStarted = NDIFrameTestGate()
		let synchronizationRelease = NDIFrameTestGate()
		let source = NDIFrameSource(
			player: NDIPlayer(name: "Test"),
			registerFrames: { _, including, onDroppedFrame in
				upstream.register(
					including: including,
					onDroppedFrame: onDroppedFrame,
				)
			},
			synchronizeRegisteredFrameDelivery: {
				synchronizationStarted.open()
				await synchronizationRelease.wait()
			},
		)
		let drops = Mutex<[FrameSourceDrop]>([])
		let frames = await source.frames(
			bufferingPolicy: .recording,
			onDrop: { drop in
				drops.withLock { $0.append(drop) }
			},
		)
		var frameIterator = frames.makeAsyncIterator()

		upstream.send(.marker(NDIFrameMarker(id: firstID)))
		await synchronizationStarted.wait()
		upstream.send(.marker(NDIFrameMarker(id: droppedID)))
		upstream.send(.marker(NDIFrameMarker(id: replacementID)))
		synchronizationRelease.open()

		let firstDelivery = try #require(await frameIterator.next())
		guard case let .boundary(receivedFirstID) = firstDelivery.frame else {
			Issue.record("Expected the first boundary")
			return
		}
		let replacementDelivery = try #require(await frameIterator.next())
		guard case let .boundary(receivedReplacementID) = replacementDelivery.frame else {
			Issue.record("Expected the actual replacement boundary")
			return
		}
		expectNoDifference(firstDelivery.sequence, 1)
		expectNoDifference(receivedFirstID, firstID)
		expectNoDifference(replacementDelivery.sequence, 2)
		expectNoDifference(receivedReplacementID, replacementID)
		expectNoDifference(drops.withLock { $0 }, [
			FrameSourceDrop(
				media: .boundary(droppedID),
				cause: .subscriberBuffer,
				presentationTime: nil,
				replacementSequence: 2,
			),
		])

		upstream.finish()
		_ = try await frameIterator.next()
	}

	@Test
	func coordinatorSequencesLocallyAndReportsBoundaryReplacement() async throws {
		let (upstream, upstreamContinuation) = AsyncStream<NDIReceivedFrame>.makeStream(
			bufferingPolicy: .unbounded,
		)
		let drops = Mutex<[FrameSourceDrop]>([])
		let (processedDrops, processedDropsContinuation) = AsyncStream<Void>.makeStream(
			bufferingPolicy: .bufferingNewest(1),
		)
		let coordinator = NDIFrameDeliveryCoordinator()
		let frames = coordinator.frames(
			from: upstream,
			bufferingPolicy: .bufferingNewest(1),
			onDrop: { drop in
				let dropCount = drops.withLock { drops in
					drops.append(drop)
					return drops.count
				}
				if dropCount == 2 {
					processedDropsContinuation.yield()
				}
			},
			isAudioEnabled: false,
		)

		let firstID = UUID()
		let secondID = UUID()
		let thirdID = UUID()
		upstreamContinuation.yield(.marker(NDIFrameMarker(id: firstID)))
		upstreamContinuation.yield(.marker(NDIFrameMarker(id: secondID)))
		upstreamContinuation.yield(.marker(NDIFrameMarker(id: thirdID)))

		var processedDropsIterator = processedDrops.makeAsyncIterator()
		_ = await processedDropsIterator.next()
		coordinator.synchronizeDelivery()

		var frameIterator = frames.makeAsyncIterator()
		let delivery = try #require(await frameIterator.next())
		guard case let .boundary(receivedID) = delivery.frame else {
			Issue.record("Expected the newest boundary")
			return
		}
		expectNoDifference(delivery.sequence, 3)
		expectNoDifference(receivedID, thirdID)
		expectNoDifference(drops.withLock { $0 }, [
			FrameSourceDrop(
				media: .boundary(firstID),
				cause: .subscriberBuffer,
				presentationTime: nil,
				replacementSequence: 2,
			),
			FrameSourceDrop(
				media: .boundary(secondID),
				cause: .subscriberBuffer,
				presentationTime: nil,
				replacementSequence: 3,
			),
		])

		upstreamContinuation.finish()
	}
}

private final class NDIFrameTestUpstream: Sendable {
	private struct State: Sendable {
		var including: NDIPlayer.FrameInclusion?
		var onDroppedFrame: NDIPlayer.DroppedFrameHandler?
	}

	private let state = Mutex(State())
	private let stream: NDIPlayer.FrameStream
	private let continuation: NDIPlayer.FrameStream.Continuation

	init() {
		(stream, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
	}

	func register(
		including: @escaping NDIPlayer.FrameInclusion,
		onDroppedFrame: NDIPlayer.DroppedFrameHandler?,
	) -> NDIPlayer.FrameStream {
		state.withLock {
			$0.including = including
			$0.onDroppedFrame = onDroppedFrame
		}
		return stream
	}

	func send(_ frame: NDIReceivedFrame) {
		let callbacks = state.withLock { ($0.including, $0.onDroppedFrame) }
		guard let including = callbacks.0 else {
			preconditionFailure("Register the test upstream before sending frames")
		}
		guard including(frame) else { return }
		if case let .dropped(droppedFrame) = continuation.yield(frame) {
			callbacks.1?(droppedFrame)
		}
	}

	func finish() {
		continuation.finish()
	}
}

private final class NDIFrameTestGate: Sendable {
	private let stream: AsyncStream<Void>
	private let continuation: AsyncStream<Void>.Continuation

	init() {
		(stream, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
	}

	func wait() async {
		for await _ in stream {
			return
		}
	}

	func open() {
		continuation.yield()
		continuation.finish()
	}
}

private extension NDIFrameBufferingPolicy {
	var asyncStreamPolicy: AsyncStream<NDIReceivedFrame>.Continuation.BufferingPolicy {
		switch self {
		case .unbounded:
			.unbounded
		case let .bufferingOldest(limit):
			.bufferingOldest(limit)
		case let .bufferingNewest(limit):
			.bufferingNewest(limit)
		}
	}
}
