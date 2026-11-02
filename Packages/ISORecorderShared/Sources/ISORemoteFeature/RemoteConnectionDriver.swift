import Foundation
import ISORecorderProtocol
import ISORecorderTransport
import Network

public struct DiscoveredRecorder: Identifiable, Equatable, Sendable {
	public var id: UUID
	public var name: String
	public var endpoint: NWEndpoint
	public var versions: ProtocolVersions
	public init(id: UUID, name: String, endpoint: NWEndpoint, versions: ProtocolVersions = .init()) {
		self.id = id; self.name = name; self.endpoint = endpoint; self.versions = versions
	}

	public static func deduplicated(_ results: [Self]) -> [Self] {
		var unique: [UUID: Self] = [:]
		for result in results {
			unique[result.id] = result
		}
		return unique.values.sorted { $0.name == $1.name ? $0.id.uuidString < $1.id.uuidString : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
	}
}

@MainActor
public protocol RemoteConnectionDriver: AnyObject {
	func browse(results: @escaping @MainActor @Sendable ([DiscoveredRecorder]) -> Void, failure: @escaping @MainActor @Sendable (any Error) -> Void)
	func stopBrowsing()
	func connect(to endpoint: NWEndpoint, ready: @escaping @MainActor @Sendable () -> Void, message: @escaping @MainActor @Sendable (RemoteEnvelope) -> Void, closed: @escaping @MainActor @Sendable ((any Error)?) -> Void)
	func send(_ envelope: RemoteEnvelope)
	func heartbeat()
	func disconnect()
}

@MainActor
public final class NetworkRemoteConnectionDriver: RemoteConnectionDriver {
	private var browser: NWBrowser?
	private var channel: WebSocketChannel?
	public init() {}
	public func browse(results: @escaping @MainActor @Sendable ([DiscoveredRecorder]) -> Void, failure: @escaping @MainActor @Sendable (any Error) -> Void) {
		stopBrowsing()
		let parameters = NWParameters.tcp
		parameters.includePeerToPeer = true
		let browser = NWBrowser(for: .bonjourWithTXTRecord(type: RemoteProtocol.serviceType, domain: nil), using: parameters)
		browser.browseResultsChangedHandler = { values, _ in
			let recorders = values.compactMap { result -> DiscoveredRecorder? in
				guard case let .bonjour(txt) = result.metadata,
				      let rawID = txt["id"], let id = UUID(uuidString: rawID),
				      let minimum = txt["protocolMin"].flatMap(Int.init), let maximum = txt["protocolMax"].flatMap(Int.init)
				else { return nil }
				return .init(id: id, name: txt["name"] ?? "ISORecorder", endpoint: result.endpoint, versions: .init(minimum: minimum, maximum: maximum))
			}
			Task { @MainActor in results(DiscoveredRecorder.deduplicated(recorders)) }
		}
		browser.stateUpdateHandler = { state in
			if case let .failed(error) = state { Task { @MainActor in failure(error) } }
			if case let .waiting(error) = state { Task { @MainActor in failure(error) } }
		}
		self.browser = browser
		browser.start(queue: .main)
	}

	public func stopBrowsing() { browser?.cancel(); browser = nil }
	public func connect(to endpoint: NWEndpoint, ready: @escaping @MainActor @Sendable () -> Void, message: @escaping @MainActor @Sendable (RemoteEnvelope) -> Void, closed: @escaping @MainActor @Sendable ((any Error)?) -> Void) {
		disconnect()
		let channel = WebSocketChannel(endpoint: endpoint)
		self.channel = channel
		channel.onReady = ready
		channel.onMessage = message
		channel.onClose = closed
		channel.start()
	}

	public func send(_ envelope: RemoteEnvelope) { channel?.send(envelope) }
	public func heartbeat() { channel?.heartbeat() }
	public func disconnect() {
		let channel = channel
		self.channel = nil
		channel?.onClose = nil
		channel?.close()
	}
}
