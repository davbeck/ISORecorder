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
	@Test func transportsShareCommandsAndHandleFailuresIndependently() async throws {
		let manager = RecordingManagerMock()
		manager.recordingDirectory = .temporaryDirectory.appending(component: UUID().uuidString)
		defer { try? FileManager.default.removeItem(at: manager.recordingDirectory) }
		try await withDependencies {
			$0.recordingManager = manager
			$0.continuousClock = ContinuousClock()
			$0.proPresenter = .init(client: { nil })
		} operation: {
			let httpPort = try await availablePort()
			let identity = RemoteIdentity(id: UUID(), name: "Integration Recorder", appVersion: "1", buildVersion: "1")
			var listenerAttempts = 0
			var webSocketListener: NWListener?
			let service = RemoteControlService(identity: identity, httpPort: httpPort) { parameters in
				listenerAttempts += 1
				if listenerAttempts == 1 { throw NWError.posix(.EADDRINUSE) }
				let listener = try NWListener(using: parameters, on: .any)
				webSocketListener = listener
				return listener
			}
			defer { Task { await service.stop() } }
			await service.start()
			#expect(service.webSocketPort == nil)
			try await expectHTTPRecordingActive(true, port: httpPort)
			#expect(manager.isActive)
			try await expectHTTPRecordingActive(false, port: httpPort)
			#expect(!manager.isActive)
			await service.start()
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
			let (data, response) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(httpPort)/recording/status")!)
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
			var request = URLRequest(url: URL(string: "http://127.0.0.1:\(httpPort)/recording/stop")!)
			request.httpMethod = "PUT"
			let (stopData, _) = try await URLSession.shared.data(for: request)
			let stopJSON = try #require(JSONSerialization.jsonObject(with: stopData) as? [String: Any])
			#expect(NSDictionary(dictionary: stopJSON).isEqual(to: ["success": true, "isActive": false]))
			#expect(!manager.isActive)
			first.channel.heartbeat(); second.channel.heartbeat()
			try await first.command(.requestSnapshot)

			let listener = try #require(webSocketListener)
			let stateHandler = try #require(listener.stateUpdateHandler)
			let (states, continuation) = AsyncStream<NWListener.State>.makeStream()
			listener.stateUpdateHandler = { state in
				stateHandler(state)
				continuation.yield(state)
			}
			stateHandler(.failed(NWError.posix(.EIO)))
			for await state in states {
				if case .cancelled = state { break }
			}
			continuation.finish()
			#expect(service.webSocketPort == nil)
			try await expectHTTPRecordingActive(true, port: httpPort)
			#expect(manager.isActive)
			try await expectHTTPRecordingActive(false, port: httpPort)
			#expect(!manager.isActive)

			await service.start()
			let restarted = try RemoteTestPeer(port: #require(service.webSocketPort))
			defer { restarted.channel.close() }
			_ = try await restarted.next { $0.kind == "snapshot" }
			// A late callback from the old listener must not stop its replacement.
			stateHandler(.failed(NWError.posix(.EIO)))
			try await restarted.command(.setSectionName("After WebSocket Restart"))
			#expect(manager.currentItemName == "After WebSocket Restart")

			// The occupied HTTP port must not prevent another WebSocket listener from starting.
			let secondService = RemoteControlService(identity: .init(id: UUID(), name: "HTTP Conflict", appVersion: "1", buildVersion: "1"), httpPort: httpPort)
			defer { Task { await secondService.stop() } }
			await secondService.start()
			let independent = try RemoteTestPeer(port: #require(secondService.webSocketPort))
			defer { independent.channel.close() }
			_ = try await independent.next { $0.kind == "snapshot" }
			try await independent.command(.setSectionName("After HTTP Failure"))
			#expect(manager.currentItemName == "After HTTP Failure")
			await secondService.stop()
			try await expectHTTPRecordingActive(true, port: httpPort)
			try await expectHTTPRecordingActive(false, port: httpPort)
			await service.stop()
		}
	}

	private func expectHTTPRecordingActive(_ isActive: Bool, port: UInt16) async throws {
		let path = isActive ? "start" : "stop"
		var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/recording/\(path)")!)
		request.httpMethod = "PUT"
		let (data, response) = try await URLSession.shared.data(for: request)
		#expect((response as? HTTPURLResponse)?.statusCode == 200)
		let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
		#expect(NSDictionary(dictionary: json).isEqual(to: ["success": true, "isActive": isActive]))
	}

	private func availablePort() async throws -> UInt16 {
		let listener = try NWListener(using: .tcp, on: .any)
		let (states, continuation) = AsyncStream<NWListener.State>.makeStream()
		listener.newConnectionHandler = { $0.cancel() }
		listener.stateUpdateHandler = { continuation.yield($0) }
		listener.start(queue: .main)
		defer { listener.cancel(); continuation.finish() }
		var port: UInt16?
		for await state in states {
			if case .ready = state {
				port = listener.port?.rawValue
				listener.cancel()
			}
			if case let .failed(error) = state { throw error }
			if case .cancelled = state { break }
		}
		return try #require(port)
	}
}
