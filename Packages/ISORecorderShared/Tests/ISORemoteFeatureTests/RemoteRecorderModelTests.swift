import Dependencies
import DependenciesTestSupport
import Foundation
import ISORecorderProtocol
import NDI
import Network
import Testing
@testable import ISORemoteFeature

@MainActor
final class Driver: RemoteConnectionDriver {
	var results: (@MainActor @Sendable ([DiscoveredRecorder]) -> Void)?
	var ready: (@MainActor @Sendable () -> Void)?
	var message: (@MainActor @Sendable (RemoteEnvelope) -> Void)?
	var closed: (@MainActor @Sendable ((any Error)?) -> Void)?
	var sent: [RemoteEnvelope] = []
	var connections = 0
	var disconnects = 0
	var browsing = false
	func browse(results: @escaping @MainActor @Sendable ([DiscoveredRecorder]) -> Void, failure: @escaping @MainActor @Sendable (any Error) -> Void) { self.results = results; browsing = true }
	func stopBrowsing() { browsing = false }
	func connect(to endpoint: NWEndpoint, ready: @escaping @MainActor @Sendable () -> Void, message: @escaping @MainActor @Sendable (RemoteEnvelope) -> Void, closed: @escaping @MainActor @Sendable ((any Error)?) -> Void) {
		connections += 1; self.ready = ready; self.message = message; self.closed = closed
	}

	func send(_ envelope: RemoteEnvelope) { sent.append(envelope) }
	func heartbeat() {}
	func disconnect() { disconnects += 1 }
	func handshake(id: UUID) {
		ready?()
		message?(.init(.hello(.init(id: id, name: "Recorder", appVersion: "1", buildVersion: "1"))))
		message?(.init(.snapshot(.init()), revision: 1))
	}
}

@MainActor
@Suite(.dependencies { $0.continuousClock = TestClock() }) struct RemoteRecorderModelTests {
	private func recorder(_ id: UUID = UUID(), name: String = "Recorder") -> DiscoveredRecorder { .init(id: id, name: name, endpoint: .hostPort(host: "localhost", port: 1234)) }

	@Test func restoresSelectionDeduplicatesAndRemovesDiscoveryResults() {
		let driver = Driver(), chosen = recorder(), other = recorder(name: "Other")
		let model = RemoteRecorderModel(driver: driver, selectedID: chosen.id)
		model.setForeground(true)
		driver.results?([chosen, chosen, other])
		#expect(model.recorders.count == 2)
		#expect(driver.connections == 1)
		driver.handshake(id: chosen.id)
		#expect(model.isConnected)
		driver.results?([chosen])
		#expect(model.recorders == [chosen])
		model.setForeground(false)
		#expect(!driver.browsing)
		#expect(model.selectedID == chosen.id)
		#expect(model.snapshot == nil)
		#expect(model.players.isEmpty)
		#expect(!model.canControl)
	}

	@Test func commandsAreCorrelatedAndDisabledWhileStarting() {
		let driver = Driver(), chosen = recorder()
		let model = RemoteRecorderModel(driver: driver, selectedID: chosen.id)
		model.setRecordingActive(true)
		#expect(driver.sent.isEmpty)
		model.setForeground(true); driver.results?([chosen]); driver.handshake(id: chosen.id)
		model.setRecordingActive(true)
		let request = driver.sent.last!
		#expect(request.payload == .command(.setRecordingActive(true)))
		#expect(!model.canControl)
		driver.message?(.init(.response(.init()), requestID: request.id))
		#expect(model.inFlight.isEmpty)
		#expect(model.canControl)
		model.setForeground(false)
	}

	@Test func revisionGapRequestsOneSnapshot() {
		let driver = Driver(), chosen = recorder()
		let model = RemoteRecorderModel(driver: driver, selectedID: chosen.id)
		model.setForeground(true); driver.results?([chosen]); driver.handshake(id: chosen.id)
		let gap = RemoteEnvelope(.update(.init(previous: .init(), current: .init())), revision: 4)
		driver.message?(gap); driver.message?(gap)
		#expect(driver.sent.count(where: { $0.payload == .command(.requestSnapshot) }) == 1)
		#expect(!model.canControl)
		driver.message?(.init(.snapshot(.init()), revision: 5))
		#expect(model.canControl)
		model.setForeground(false)
	}

	@Test func reconnectUsesInjectedClockAndBackgroundCancelsIt() async {
		let driver = Driver(), chosen = recorder(), clock = TestClock()
		await withDependencies { $0.continuousClock = clock } operation: {
			let model = RemoteRecorderModel(driver: driver, selectedID: chosen.id)
			model.setForeground(true); driver.results?([chosen]); driver.handshake(id: chosen.id)
			driver.closed?(RemoteProtocolError.disconnected)
			#expect(model.connectionState == .reconnecting)
			await Task.megaYield()
			await clock.advance(by: .seconds(1))
			#expect(driver.connections == 2)
			driver.closed?(nil)
			model.setForeground(false)
			await clock.advance(by: .seconds(60))
			#expect(driver.connections == 2)
			#expect(RemoteRecorderModel.reconnectDelay(attempt: 20) == .seconds(30))
		}
	}

	@Test func selectionPersistsAndRejectsWrongIdentity() {
		let driver = Driver(), chosen = recorder()
		var persisted: UUID?
		let model = RemoteRecorderModel(driver: driver, saveSelection: { persisted = $0 })
		model.setForeground(true); driver.results?([chosen]); model.select(chosen.id)
		#expect(persisted == chosen.id)
		driver.handshake(id: UUID())
		#expect(model.connectionState == .incompatible)
		#expect(!model.canControl)
		model.setForeground(false)
	}

	@Test func previewsUseLowestVideoOnlyAndReleaseOnBackground() {
		let driver = Driver(), chosen = recorder()
		let model = RemoteRecorderModel(driver: driver, selectedID: chosen.id)
		model.setForeground(true); driver.results?([chosen]); driver.handshake(id: chosen.id)
		var snapshot = RecorderSnapshot()
		var source = RemoteSource(id: UUID(), name: "Camera")
		source.preview = .directNDI(name: "Test Camera")
		snapshot.sources = [source]
		driver.message?(.init(.snapshot(snapshot), revision: 2))
		weak var player = model.players[source.id]
		#expect(player?.configuration.bandwidth == .lowest)
		#expect(player?.configuration.capturedMedia == [.video])
		model.setForeground(false)
		#expect(model.players.isEmpty)
		#expect(player == nil)
	}
}
