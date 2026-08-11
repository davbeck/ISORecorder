import CustomDump
import Foundation
import NDI
import Synchronization
import Testing
@testable import ISORecorderShared

@Suite("NDIFrameSource")
struct NDIFrameSourceTests {
	@Test
	func unboundedBridgeSequencesLocallyAndReportsBoundaryReplacement() async throws {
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
