import Dependencies
import Foundation
import ISORecorderProtocol
import NDI
import Observation

public enum RemoteConnectionState: String, Sendable {
	case discovering = "Discovering"
	case connecting = "Connecting"
	case connected = "Connected"
	case reconnecting = "Reconnecting"
	case disconnected = "Disconnected"
	case incompatible = "Update required"
}

@MainActor
@Observable
public final class RemoteRecorderModel {
	@ObservationIgnored @Dependency(\.continuousClock) private var clock
	public private(set) var recorders: [DiscoveredRecorder] = []
	public private(set) var selectedID: UUID?
	public private(set) var identity: RemoteIdentity?
	public private(set) var connectionState = RemoteConnectionState.disconnected
	public private(set) var state = RemoteState()
	public private(set) var inFlight: [UUID: RemoteCommand] = [:]
	public private(set) var players: [UUID: NDIPlayer] = [:]
	public private(set) var logs: [LogEntry] = []
	public private(set) var metrics: ProcessMetrics?
	public var errorMessage: String?
	public var isRenamingSection = false
	public var showsLogs = false
	public private(set) var isForeground = false
	public var snapshot: RecorderSnapshot? { state.snapshot }
	public var isConnected: Bool { connectionState == .connected && !state.needsSnapshot }
	public var canControl: Bool { isConnected && snapshot?.state.isTransitioning == false && !inFlight.values.contains(where: { if case .setRecordingActive = $0 { true } else { false } }) }
	public var isRecording: Bool { snapshot?.state == .recording }
	public var selectedName: String { identity?.name ?? recorders.first(where: { $0.id == selectedID })?.name ?? "ISORecorder" }
	@ObservationIgnored private let driver: any RemoteConnectionDriver
	@ObservationIgnored private let saveSelection: (UUID?) -> Void
	@ObservationIgnored private let client: RemoteIdentity
	@ObservationIgnored private var reconnectTask: Task<Void, Never>?
	@ObservationIgnored private var heartbeatTask: Task<Void, Never>?
	@ObservationIgnored private var connectionTimeout: Task<Void, Never>?
	@ObservationIgnored private var generation = UUID()
	@ObservationIgnored private var retryAttempt = 0
	@ObservationIgnored private var logViewCount = 0
	@ObservationIgnored private var previewNames: [UUID: String] = [:]
	@ObservationIgnored private var handshakeComplete = false

	public convenience init() {
		self.init(driver: NetworkRemoteConnectionDriver(), selectedID: UserDefaults.standard.string(forKey: "selectedRecorderID").flatMap(UUID.init(uuidString:)), saveSelection: { UserDefaults.standard.set($0?.uuidString, forKey: "selectedRecorderID") })
	}

	public init(driver: any RemoteConnectionDriver, selectedID: UUID? = nil, saveSelection: @escaping (UUID?) -> Void = { _ in }) {
		self.driver = driver; self.selectedID = selectedID; self.saveSelection = saveSelection
		client = .init(id: UUID(), name: "ISORemote", appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0", buildVersion: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1")
	}

	public func setForeground(_ active: Bool) {
		guard active != isForeground else { return }
		isForeground = active
		if active {
			beginDiscovery()
		} else {
			disconnect(); driver.stopBrowsing(); recorders = []; state = .init(); identity = nil; logs = []; metrics = nil
		}
	}

	public func select(_ id: UUID?) {
		guard id != selectedID else { return }
		disconnect(); selectedID = id; saveSelection(id); identity = nil; state = .init(); logs = []; metrics = nil
		retryAttempt = 0; errorMessage = nil
		if id != nil { connectSelected() }
	}

	public func reconnect() {
		disconnect(); retryAttempt = 0; errorMessage = nil; beginDiscovery(); connectSelected()
	}

	private func beginDiscovery() {
		guard isForeground else { return }
		connectionState = .discovering
		driver.browse(results: { [weak self] in self?.receiveDiscovery($0) }, failure: { [weak self] in self?.errorMessage = $0.localizedDescription })
	}

	private func receiveDiscovery(_ results: [DiscoveredRecorder]) {
		guard isForeground else { return }
		recorders = DiscoveredRecorder.deduplicated(results)
		if connectionState == .discovering || connectionState == .disconnected { connectSelected() }
	}

	private func connectSelected() {
		guard isForeground, let recorder = recorders.first(where: { $0.id == selectedID }) else { return }
		guard recorder.versions.supports(RemoteProtocol.version) else {
			connectionState = .incompatible; errorMessage = RemoteProtocolError.incompatibleVersion.localizedDescription; return
		}
		generation = UUID()
		let generation = generation
		connectionState = .connecting
		driver.connect(to: recorder.endpoint, ready: { [weak self] in
			guard let self, self.generation == generation else { return }
			self.driver.send(.init(.hello(self.client)))
		}, message: { [weak self] in
			guard self?.generation == generation else { return }; self?.receive($0)
		}, closed: { [weak self] error in
			guard self?.generation == generation else { return }; self?.connectionLost(error)
		})
		let clock = clock
		connectionTimeout?.cancel()
		connectionTimeout = Task { [weak self] in
			do { try await clock.sleep(for: .seconds(10)) } catch { return }
			guard self?.generation == generation else { return }
			self?.connectionLost(RemoteProtocolError.disconnected)
		}
	}

	private func receive(_ envelope: RemoteEnvelope) {
		if !handshakeComplete, envelope.kind != "hello" { return }
		switch envelope.payload {
		case let .hello(identity):
			guard identity.id == selectedID, identity.versions.supports(RemoteProtocol.version) else {
				disconnect(); connectionState = .incompatible; errorMessage = RemoteProtocolError.incompatibleVersion.localizedDescription; return
			}
			self.identity = identity
			handshakeComplete = true
			logs = []; metrics = nil
		case .snapshot:
			guard identity != nil else { return }
			state.receive(envelope); connectionState = .connected; retryAttempt = 0; errorMessage = nil; connectionTimeout?.cancel()
			reconcilePlayers()
			startHeartbeat()
			if logViewCount > 0 { send(.subscribeLogs) }
		case .update:
			if !state.receive(envelope) { send(.requestSnapshot) } else { reconcilePlayers() }
		case .meters:
			state.receive(envelope)
		case let .response(result):
			if let id = envelope.requestID { inFlight[id] = nil }
			if let error = result.error { errorMessage = error }
		case let .logs(entries):
			logs.append(contentsOf: entries)
			if logs.count > 500 { logs.removeFirst(logs.count - 500) }
		case let .metrics(metrics): self.metrics = metrics
		case let .failure(message): errorMessage = message
		default: break
		}
	}

	@discardableResult
	public func send(_ command: RemoteCommand) -> UUID? {
		guard connectionState == .connected else { return nil }
		switch command {
		case .setRecordingActive, .setSectionName: guard canControl else { return nil }
		case .chop: guard canControl && isRecording else { return nil }
		default: break
		}
		if case .requestSnapshot = command {
			guard !inFlight.values.contains(.requestSnapshot) else { return nil }
		}
		let envelope = RemoteEnvelope(.command(command), revision: state.revision)
		inFlight[envelope.id] = command; driver.send(envelope)
		return envelope.id
	}

	public func setRecordingActive(_ active: Bool) { guard canControl else { return }; send(.setRecordingActive(active)) }
	public func chop() { guard canControl && isRecording else { return }; send(.chop) }
	public func setSectionName(_ name: String) { guard canControl else { return }; send(.setSectionName(name)) }
	public func beginLogs() { logViewCount += 1; if logViewCount == 1 { logs = []; send(.subscribeLogs) } }
	public func endLogs() { logViewCount = max(0, logViewCount - 1); if logViewCount == 0 { send(.unsubscribeLogs) } }
	private func reconcilePlayers() {
		let names = Dictionary(uniqueKeysWithValues: (snapshot?.sources ?? []).compactMap { source in source.preview.sourceName.map { (source.id, $0) } })
		for id in players.keys where names[id] != previewNames[id] {
			players[id] = nil
		}
		for (id, name) in names where players[id] == nil {
			players[id] = NDIPlayer.player(for: name, configuration: .init(bandwidth: .lowest, capturedMedia: [.video]))
		}
		previewNames = names
	}

	private func startHeartbeat() {
		guard heartbeatTask == nil else { return }
		let timer = clock.timer(interval: .seconds(15))
		heartbeatTask = Task { [weak self] in
			for await _ in timer {
				self?.driver.heartbeat()
			}
		}
	}

	private func disconnect() {
		handshakeComplete = false
		generation = UUID(); reconnectTask?.cancel(); reconnectTask = nil; heartbeatTask?.cancel(); heartbeatTask = nil; connectionTimeout?.cancel(); connectionTimeout = nil
		driver.disconnect(); players = [:]; previewNames = [:]; inFlight = [:]; state.clearMeters(); connectionState = .disconnected
	}

	private func connectionLost(_ error: (any Error)?) {
		disconnect()
		if let error { errorMessage = error.localizedDescription }
		guard isForeground, selectedID != nil else { return }
		connectionState = .reconnecting
		let delay = Self.reconnectDelay(attempt: retryAttempt)
		retryAttempt += 1
		let clock = clock
		reconnectTask = Task { [weak self] in
			do { try await clock.sleep(for: delay) } catch { return }
			guard let self else { return }
			self.reconnectTask = nil; self.connectionState = .disconnected
			self.connectSelected()
		}
	}

	public static func reconnectDelay(attempt: Int) -> Duration { .seconds(min(30, pow(2, Double(min(attempt, 5))))) }
	deinit { reconnectTask?.cancel(); heartbeatTask?.cancel(); connectionTimeout?.cancel() }
}
