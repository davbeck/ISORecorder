import Dependencies
import Foundation
import ISORecorderProtocol
import ISORecorderTransport
import Network

@MainActor
public protocol RemoteControlServerProtocol: Sendable {
	func start() async
	func stop() async
	var port: UInt16 { get }
}

@MainActor
public final class RemoteControlService: RemoteControlServerProtocol {
	public nonisolated let port: UInt16
	@Dependency(\.continuousClock) private var clock
	private let gateway = RecorderCommandGateway()
	private let publisher = RecorderStatePublisher()
	private let metricsSampler = ProcessMetricsSampler()
	private var http: HTTPAutomationServer?
	private var listener: NWListener?
	private var sessions: [UUID: Session] = [:]
	private var revision: UInt64 = 0
	private var heartbeat: Task<Void, Never>?
	private var identity: RemoteIdentity?
	private let configuredIdentity: RemoteIdentity?
	private let makeWebSocketListener: @MainActor @Sendable (NWParameters) throws -> NWListener
	public var webSocketPort: UInt16? { listener?.port?.rawValue }
	private var completedCommands: [(key: CommandKey, result: CommandResult)] = []
	private var commands: [CommandKey: Task<CommandResult, Never>] = [:]
	private struct CommandKey: Hashable { var client: UUID; var request: UUID }
	private struct Session {
		var channel: WebSocketChannel
		var client: RemoteIdentity?
		var logs: Task<Void, Never>?
		var metrics: Task<Void, Never>?
		var handshakeTimeout: Task<Void, Never>?
	}

	public convenience nonisolated init() { self.init(identity: nil) }
	nonisolated init(
		identity: RemoteIdentity?,
		httpPort: UInt16 = RemoteProtocol.httpPort,
		makeWebSocketListener: @escaping @MainActor @Sendable (NWParameters) throws -> NWListener = { try NWListener(using: $0, on: .any) },
	) {
		configuredIdentity = identity
		port = httpPort
		self.makeWebSocketListener = makeWebSocketListener
	}

	public func start() async {
		if http == nil {
			let http = HTTPAutomationServer(gateway: gateway, port: port)
			do {
				try await http.start()
				self.http = http
			} catch {
				log.error("Couldn’t start HTTP automation", error)
				http.stop()
			}
		}
		guard listener == nil else { return }
		let identity = configuredIdentity ?? RemoteIdentity(id: Self.instanceID(), name: Host.current().localizedName ?? "ISORecorder", appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0", buildVersion: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1")
		self.identity = identity
		do {
			let parameters = WebSocketChannel.parameters()
			parameters.acceptLocalOnly = true
			let listener = try makeWebSocketListener(parameters)
			let (states, stateContinuation) = AsyncStream<NWListener.State>.makeStream()
			defer { stateContinuation.finish() }
			listener.newConnectionHandler = { [weak self] connection in Task { @MainActor in self?.accept(connection) } }
			listener.stateUpdateHandler = { [weak self, weak listener] state in
				stateContinuation.yield(state)
				Task { @MainActor in
					guard let self, let listener, self.listener === listener else { return }
					if case .ready = state, let port = listener.port {
						self.advertise(identity, port: port)
						log.info("Remote WebSocket listening on \(port)")
					} else if case let .failed(error) = state {
						log.error("Remote WebSocket listener", error)
						self.stopWebSocket()
					}
				}
			}
			self.listener = listener
			listener.start(queue: .main)
			for await state in states {
				if case .ready = state { break }
				if case let .failed(error) = state { throw error }
				if case .cancelled = state { throw RemoteProtocolError.disconnected }
			}
			publisher.onSnapshot = { [weak self] snapshot in
				guard let self else { return }
				let previous = self.lastBroadcast
				self.lastBroadcast = snapshot
				self.revision += 1
				self.broadcast(.update(.init(previous: previous, current: snapshot)))
			}
			publisher.onMeters = { [weak self] meters in self?.broadcast(.meters(meters)) }
			publisher.start(instanceID: identity.id)
			let timer = clock.timer(interval: .seconds(15))
			heartbeat = Task { [weak self] in
				for await _ in timer {
					guard let self else { return }
					for session in Array(self.sessions.values) {
						session.channel.heartbeat()
					}
				}
			}
		} catch {
			log.error("Couldn’t start remote WebSocket", error)
			stopWebSocket()
		}
	}

	private var lastBroadcast = RecorderSnapshot()

	public func stop() async {
		stopWebSocket()
		http?.stop(); http = nil
	}

	private func stopWebSocket() {
		heartbeat?.cancel(); heartbeat = nil
		listener?.cancel(); listener = nil
		for session in Array(sessions.values) {
			session.channel.close()
		}
		sessions = [:]; publisher.stop()
	}

	private static func instanceID() -> UUID {
		if let stored = UserDefaults.standard.string(forKey: "remoteRecorderInstanceID"), let id = UUID(uuidString: stored) { return id }
		let id = UUID()
		UserDefaults.standard.set(id.uuidString, forKey: "remoteRecorderInstanceID")
		return id
	}

	private func advertise(_ identity: RemoteIdentity, port: NWEndpoint.Port) {
		var service = NWListener.Service(name: "\(identity.name) \(identity.id.uuidString.prefix(8))", type: RemoteProtocol.serviceType)
		service.txtRecordObject = NWTXTRecord(["id": identity.id.uuidString, "name": identity.name, "protocolMin": "1", "protocolMax": "1", "webSocketPort": String(port.rawValue), "httpPort": String(self.port), "appVersion": identity.appVersion])
		listener?.service = service
	}

	private func accept(_ connection: NWConnection) {
		let channel = WebSocketChannel(connection: connection)
		let id = channel.id
		channel.onMessage = { [weak self] message in self?.receive(message, from: id) }
		channel.onClose = { [weak self] error in
			if let error { log.warning("Remote connection closed: \(error)") }
			self?.remove(id)
		}
		let clock = clock
		let timeout = Task { [weak self, weak channel] in
			do { try await clock.sleep(for: .seconds(10)) } catch { return }
			if self?.sessions[id]?.client == nil { channel?.close() }
		}
		sessions[id] = .init(channel: channel, handshakeTimeout: timeout)
		channel.start()
	}

	private func remove(_ id: UUID) {
		guard let session = sessions.removeValue(forKey: id) else { return }
		session.logs?.cancel(); session.metrics?.cancel(); session.handshakeTimeout?.cancel()
		publisher.setDashboardActive(sessions.values.contains { $0.client != nil })
	}

	private func receive(_ envelope: RemoteEnvelope, from id: UUID) {
		guard let session = sessions[id] else { return }
		if case let .hello(client) = envelope.payload, session.client == nil {
			guard client.versions.supports(RemoteProtocol.version), let identity else {
				session.channel.send(.init(.failure(RemoteProtocolError.incompatibleVersion.localizedDescription))); session.channel.close(); return
			}
			sessions[id]?.client = client
			session.handshakeTimeout?.cancel()
			session.channel.send(.init(.hello(identity), revision: revision))
			publisher.setDashboardActive(true)
			sendSnapshot(to: session.channel)
			return
		}
		guard let client = session.client, case let .command(command) = envelope.payload else { session.channel.close(); return }
		let key = CommandKey(client: client.id, request: envelope.id)
		if let cached = completedCommands.first(where: { $0.key == key }) {
			session.channel.send(.init(.response(cached.result), requestID: envelope.id, revision: revision)); return
		}
		Task { [self] in
			let task: Task<CommandResult, Never>
			if let running = commands[key] { task = running }
			else {
				task = Task { await gateway.execute(command) }; commands[key] = task
			}
			let result = await task.value
			if commands.removeValue(forKey: key) != nil {
				completedCommands.append((key, result))
				if completedCommands.count > 256 { completedCommands.removeFirst() }
			}
			guard let session = sessions[id] else { return }
			publisher.refresh()
			switch command {
			case .requestSnapshot: sendSnapshot(to: session.channel)
			case .subscribeLogs: subscribeLogs(id)
			case .unsubscribeLogs:
				session.logs?.cancel(); session.metrics?.cancel(); sessions[id]?.logs = nil; sessions[id]?.metrics = nil
			default: break
			}
			session.channel.send(.init(.response(result), requestID: envelope.id, revision: revision))
		}
	}

	private func sendSnapshot(to channel: WebSocketChannel) { channel.send(.init(.snapshot(publisher.snapshot), revision: revision)) }
	private func broadcast(_ payload: RemotePayload) {
		for session in Array(sessions.values) where session.client != nil {
			session.channel.send(.init(payload, revision: revision))
		}
	}

	private func subscribeLogs(_ id: UUID) {
		guard sessions[id]?.logs == nil else { return }
		sessions[id]?.logs = Task { [weak self] in
			do {
				let stream = try await LogStore.shared.subscribe(currentFile: currentLogFileURL())
				for await entries in stream {
					guard !Task.isCancelled, let self, let channel = self.sessions[id]?.channel else { return }
					// Chunk bounded history to keep each message well under the transport limit.
					for start in stride(from: 0, to: entries.count, by: 20) {
						channel.send(.init(.logs(Array(entries[start ..< min(start + 20, entries.count)])), revision: self.revision))
					}
				}
			} catch { self?.sessions[id]?.channel.send(.init(.failure(error.localizedDescription))) }
		}
		let sampler = metricsSampler
		sessions[id]?.metrics = Task { [weak self] in
			for await metrics in sampler.samples() {
				guard !Task.isCancelled, let self else { return }
				self.sessions[id]?.channel.send(.init(.metrics(metrics), revision: self.revision))
			}
		}
	}
}

@MainActor
final class RemoteControlServerMock: RemoteControlServerProtocol {
	nonisolated let port: UInt16 = 0
	nonisolated init() {}
	func start() {}
	func stop() {}
}

enum RemoteControlServerDependencyKey: DependencyKey {
	static var liveValue: any RemoteControlServerProtocol { RemoteControlService() }
	static var previewValue: any RemoteControlServerProtocol { RemoteControlServerMock() }
	static var testValue: any RemoteControlServerProtocol { RemoteControlServerMock() }
}

public extension DependencyValues {
	var remoteControlServer: any RemoteControlServerProtocol {
		get { self[RemoteControlServerDependencyKey.self] }
		set { self[RemoteControlServerDependencyKey.self] = newValue }
	}
}
