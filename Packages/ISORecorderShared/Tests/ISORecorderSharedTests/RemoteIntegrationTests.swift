import Dependencies
import Foundation
import ISORecorderProtocol
import ISORecorderTransport
import ISORemoteFeature
import Network
import Testing
@testable import ISORecorderShared

@MainActor
private final class RemoteTestPeer {
	let channel: WebSocketChannel
	let messages: AsyncStream<RemoteEnvelope>
	private let continuation: AsyncStream<RemoteEnvelope>.Continuation
	init(port: UInt16) {
		(messages, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(100))
		channel = WebSocketChannel(url: WebSocketChannel.url(host: "127.0.0.1", port: port)!)
		channel.onReady = { [channel] in channel.send(.init(.hello(.init(id: UUID(), name: "Integration Test", appVersion: "1", buildVersion: "1")))) }
		channel.onMessage = { [continuation] in continuation.yield($0) }
		channel.onClose = { [continuation] _ in continuation.finish() }
		channel.start()
	}

	func next(where matches: (RemoteEnvelope) -> Bool) async throws -> RemoteEnvelope {
		for await message in messages {
			if matches(message) { return message }
		}
		throw RemoteProtocolError.disconnected
	}

	func command(_ command: RemoteCommand, id: UUID = UUID()) async throws {
		channel.send(.init(.command(command), id: id))
		let response = try await next { $0.requestID == id }
		guard case let .response(result) = response.payload else { throw RemoteProtocolError.invalidMessage }
		#expect(result.succeeded)
	}
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct RemoteIntegrationTests {
	@Test func twoWebSocketsAndHTTPShareCommandsAndIndependentLogs() async throws {
		let manager = RecordingManagerMock()
		manager.recordingDirectory = .temporaryDirectory.appending(component: UUID().uuidString)
		defer { try? FileManager.default.removeItem(at: manager.recordingDirectory) }
		try await withDependencies {
			$0.recordingManager = manager
			$0.continuousClock = ContinuousClock()
			$0.proPresenter = .init(client: { nil })
		} operation: {
			let identity = RemoteIdentity(id: UUID(), name: "Integration Recorder", appVersion: "1", buildVersion: "1")
			let service = RemoteControlService(identity: identity)
			await service.start()
			defer { Task { await service.stop() } }
			let port = try #require(service.webSocketPort)
			let first = RemoteTestPeer(port: port), second = RemoteTestPeer(port: port)
			defer { first.channel.close(); second.channel.close() }
			_ = try await first.next { $0.kind == "snapshot" }
			_ = try await second.next { $0.kind == "snapshot" }
			let discoveryDriver = NetworkRemoteConnectionDriver()
			defer { discoveryDriver.disconnect(); discoveryDriver.stopBrowsing() }
			let (discoveredMessages, discoveredContinuation) = AsyncThrowingStream<RemoteEnvelope, any Error>.makeStream()
			var connecting = false
			discoveryDriver.browse(results: { results in
				guard !connecting, let recorder = results.first(where: { $0.id == identity.id }) else { return }
				connecting = true
				discoveryDriver.connect(to: recorder.endpoint, ready: {
					discoveryDriver.send(.init(.hello(.init(id: UUID(), name: "Bonjour Test", appVersion: "1", buildVersion: "1"))))
				}, message: { discoveredContinuation.yield($0) }, closed: { error in
					if let error { discoveredContinuation.finish(throwing: error) } else { discoveredContinuation.finish() }
				})
			}, failure: { discoveredContinuation.finish(throwing: $0) })
			for try await envelope in discoveredMessages {
				if envelope.kind == "snapshot" { break }
			}
			#expect(connecting)
			let requestID = UUID()
			try await first.command(.setSectionName("Integration Section"), id: requestID)
			try await first.command(.setSectionName("Integration Section"), id: requestID)
			#expect(manager.currentItemName == "Integration Section")
			let update = try await second.next { $0.kind == "update" }
			if case let .update(value) = update.payload { #expect(value.recorder.sectionName == "Integration Section") }
			try await first.command(.setRecordingActive(true))
			let chopID = UUID()
			try await first.command(.chop, id: chopID)
			try await first.command(.chop, id: chopID)
			#expect(manager.chopCount == 1)
			let (data, response) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:8765/recording/status")!)
			#expect((response as? HTTPURLResponse)?.statusCode == 200)
			let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
			#expect(NSDictionary(dictionary: json).isEqual(to: ["success": true, "isActive": true, "sources": []]))
			try await first.command(.subscribeLogs)
			try await second.command(.subscribeLogs)
			let token = UUID().uuidString
			await LogStore.shared.append(timestamp: Date(), level: .info, message: token)
			for peer in [first, second] {
				_ = try await peer.next { if case let .logs(entries) = $0.payload { entries.contains { $0.message == token } } else { false } }
			}
			try await second.command(.unsubscribeLogs)
			let nextToken = UUID().uuidString
			await LogStore.shared.append(timestamp: Date(), level: .info, message: nextToken)
			_ = try await first.next { if case let .logs(entries) = $0.payload { entries.contains { $0.message == nextToken } } else { false } }
			var request = URLRequest(url: URL(string: "http://127.0.0.1:8765/recording/stop")!)
			request.httpMethod = "PUT"
			let (stopData, _) = try await URLSession.shared.data(for: request)
			let stopJSON = try #require(JSONSerialization.jsonObject(with: stopData) as? [String: Any])
			#expect(NSDictionary(dictionary: stopJSON).isEqual(to: ["success": true, "isActive": false]))
			#expect(!manager.isActive)
			first.channel.heartbeat(); second.channel.heartbeat()
			try await first.command(.requestSnapshot)
			await service.stop()
		}
	}
}
