import Foundation
import ISORecorderProtocol
import Testing

@Suite struct RemoteProtocolTests {
	@Test func roundTrips() throws {
		let source = RemoteSource(id: UUID(), name: "Camera 🎥")
		var snapshot = RecorderSnapshot()
		snapshot.sources = [source]
		let messages: [RemotePayload] = [
			.hello(.init(id: UUID(), name: "Recorder", appVersion: "1", buildVersion: "2")),
			.snapshot(snapshot), .update(.init(previous: .init(), current: snapshot)),
			.command(.setRecordingActive(true)), .command(.setRecordingActive(false)),
			.command(.setSectionName("Sermon")), .command(.chop), .command(.subscribeLogs),
			.command(.unsubscribeLogs), .command(.requestSnapshot), .response(.init()),
			.response(.init(error: "Unavailable")), .meters([source.id: .init(levels: [-20, nil], peaks: [-4, nil])]),
			.logs([.init(sequence: 1, timestamp: .init(timeIntervalSince1970: 100), level: .info, message: "Started")]),
			.metrics(.init(memoryBytes: 1024, cpuPercent: 234)), .failure("Unavailable"),
		]
		for payload in messages {
			let envelope = RemoteEnvelope(payload, requestID: UUID(), revision: 42)
			#expect(try RemoteEnvelope.decode(envelope.encoded()) == envelope)
		}
	}

	@Test func rejectsIncompatibleVersionAndKind() throws {
		#expect(throws: RemoteProtocolError.incompatibleVersion) {
			try RemoteEnvelope.decode(RemoteEnvelope(.command(.chop), version: 2).encoded())
		}
		var envelope = RemoteEnvelope(.command(.chop))
		envelope.kind = "snapshot"
		#expect(throws: RemoteProtocolError.invalidMessage) { try RemoteEnvelope.decode(envelope.encoded()) }
		#expect(!ProtocolVersions(minimum: 2, maximum: 3).supports(1))
	}

	@Test func revisionGapRequiresAuthoritativeSnapshot() {
		var state = RemoteState()
		var snapshot = RecorderSnapshot()
		let first = RemoteSource(id: UUID(), name: "First")
		let second = RemoteSource(id: UUID(), name: "Second")
		snapshot.sources = [first, second]
		state.receive(.init(.snapshot(snapshot), revision: 8))
		var next = snapshot
		next.sectionName = "Next"
		next.sources = [second]
		let accepted = state.receive(.init(.update(.init(previous: snapshot, current: next)), revision: 9)); #expect(accepted)
		#expect(state.snapshot == next)
		let gap = state.receive(.init(.update(.init(previous: next, current: snapshot)), revision: 11)); #expect(!gap)
		#expect(state.needsSnapshot)
		#expect(state.snapshot == next)
		state.receive(.init(.snapshot(snapshot), revision: 15))
		#expect(!state.needsSnapshot)
		#expect(state.revision == 15)
	}

	@Test func cpuUsesActivityMonitorSemantics() {
		#expect(ProcessMetrics.cpuPercent(cpuDelta: 2.5, wallDelta: 1) == 250)
		#expect(ProcessMetrics.cpuPercent(cpuDelta: 1, wallDelta: 0) == 0)
	}
}
