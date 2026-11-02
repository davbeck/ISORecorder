import ISORecorderProtocol
import ISORecorderTransport
import Testing

@Suite struct RemoteOutboxTests {
	@Test func coalescesTelemetryWithoutReorderingRevisions() {
		var queue = RemoteOutbox()
		let first = queue.append(.init(.meters([:]), revision: 1)); #expect(first)
		let snapshot = queue.append(.init(.snapshot(.init()), revision: 2)); #expect(snapshot)
		let second = queue.append(.init(.meters([:]), revision: 2)); #expect(second)
		#expect(queue.messages.count == 2)
		let poppedSnapshot = queue.popFirst(); #expect(poppedSnapshot?.revision == 2)
		let poppedMeters = queue.popFirst(); #expect(poppedMeters?.kind == "meters")
		let empty = queue.popFirst(); #expect(empty == nil)
	}

	@Test func reliableOverflowDisconnectsInsteadOfDroppingCommands() {
		var queue = RemoteOutbox()
		for _ in 0 ..< RemoteOutbox.capacity {
			let accepted = queue.append(.init(.command(.chop))); #expect(accepted)
		}
		let rejected = queue.append(.init(.command(.chop))); #expect(!rejected)
		#expect(queue.messages.count == RemoteOutbox.capacity)
	}
}
