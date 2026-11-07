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
	private var resolver: BonjourResolver?
	public init() {}
	deinit { browser?.cancel() }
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

		if case let .service(name, type, domain, _) = endpoint {
			let resolver = BonjourResolver(name: name, type: type, domain: domain) { [weak self] result in
				guard let self else { return }
				self.resolver = nil
				switch result {
				case let .success(url): self.connectResolved(to: .url(url), ready: ready, message: message, closed: closed)
				case let .failure(error): closed(error)
				}
			}
			self.resolver = resolver
			resolver.start()
		} else { connectResolved(to: endpoint, ready: ready, message: message, closed: closed) }
	}

	private func connectResolved(to endpoint: NWEndpoint, ready: @escaping @MainActor @Sendable () -> Void, message: @escaping @MainActor @Sendable (RemoteEnvelope) -> Void, closed: @escaping @MainActor @Sendable ((any Error)?) -> Void) {
		let url: URL?
		switch endpoint {
		case let .url(value): url = value
		case let .hostPort(host, port): url = WebSocketChannel.url(host: "\(host)", port: port.rawValue)
		default: url = nil
		}
		guard let url else { closed(RemoteProtocolError.invalidMessage); return }
		let channel = WebSocketChannel(url: url)
		self.channel = channel
		channel.onReady = ready
		channel.onMessage = message
		channel.onClose = closed
		channel.start()
	}

	public func send(_ envelope: RemoteEnvelope) { channel?.send(envelope) }
	public func heartbeat() { channel?.heartbeat() }
	public func disconnect() {
		resolver?.cancel(); resolver = nil
		let channel = channel
		self.channel = nil
		channel?.onClose = nil
		channel?.close()
	}
}

@MainActor
private final class BonjourResolver: NSObject, @preconcurrency NetServiceDelegate {
	private let service: NetService
	private var completion: ((Result<URL, any Error>) -> Void)?
	init(name: String, type: String, domain: String, completion: @escaping (Result<URL, any Error>) -> Void) {
		service = NetService(domain: domain, type: type, name: name)
		self.completion = completion
		super.init()
		service.delegate = self
		service.includesPeerToPeer = true
	}

	func start() { service.resolve(withTimeout: 10) }
	func cancel() { completion = nil; service.stop(); service.delegate = nil }
	func netServiceDidResolveAddress(_ sender: NetService) {
		guard let host = sender.hostName, let port = UInt16(exactly: sender.port),
		      let url = WebSocketChannel.url(host: host, port: port)
		else {
			finish(.failure(RemoteProtocolError.invalidMessage)); return
		}
		finish(.success(url))
	}

	func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
		finish(.failure(NSError(domain: "NSNetServicesErrorDomain", code: errorDict["NSNetServicesErrorCode"]?.intValue ?? 0)))
	}

	private func finish(_ result: Result<URL, any Error>) {
		let completion = completion
		cancel()
		completion?(result)
	}
}
