import Foundation
import ISORecorderProtocol
import Network

/// Bounded per-peer output. Reliable messages preserve order; telemetry keeps its newest value.
public struct RemoteOutbox: Sendable {
	public static let capacity = 64
	public private(set) var messages: [RemoteEnvelope] = []
	public init() {}
	public mutating func append(_ envelope: RemoteEnvelope) -> Bool {
		var envelope = envelope
		if ["meters", "metrics"].contains(envelope.kind), let index = messages.firstIndex(where: { $0.kind == envelope.kind }) {
			let previous = messages.remove(at: index)
			if case let .meters(old) = previous.payload, case let .meters(new) = envelope.payload {
				envelope.payload = .meters(old.merging(new) { _, newest in newest })
			}
		}
		guard messages.count < Self.capacity else { return false }
		messages.append(envelope)
		return true
	}

	public mutating func popFirst() -> RemoteEnvelope? { messages.isEmpty ? nil : messages.removeFirst() }
}

@MainActor
public final class WebSocketChannel {
	public let id = UUID()
	public var onReady: (() -> Void)?
	public var onMessage: ((RemoteEnvelope) -> Void)?
	public var onClose: (((any Error)?) -> Void)?
	private let connection: NWConnection
	private var outbox = RemoteOutbox()
	private var sending = false
	private var closed = false
	private var awaitingPong = false
	public private(set) var isReady = false

	public static func parameters() -> NWParameters {
		let options = NWProtocolWebSocket.Options()
		options.autoReplyPing = true
		options.maximumMessageSize = RemoteProtocol.maximumMessageBytes
		let parameters = NWParameters.tcp
		parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
		parameters.includePeerToPeer = true
		return parameters
	}

	public convenience init(url: URL) {
		self.init(connection: NWConnection(to: .url(url), using: Self.parameters()))
	}

	public static func url(host: String, port: UInt16) -> URL? {
		var components = URLComponents()
		components.scheme = "ws"
		components.host = host.contains(":") ? "[\(host)]" : host
		components.port = Int(port)
		components.path = "/"
		return components.url
	}

	public init(connection: NWConnection) { self.connection = connection }

	public func start() {
		connection.stateUpdateHandler = { [weak self] state in
			Task { @MainActor in
				guard let self, !self.closed else { return }
				switch state {
				case .ready:
					self.isReady = true
					self.onReady?()
					self.receive()
				case let .failed(error), let .waiting(error): self.finish(error)
				case .cancelled: self.finish(nil)
				default: break
				}
			}
		}
		connection.start(queue: .main)
	}

	public func send(_ envelope: RemoteEnvelope) {
		guard !closed else { return }
		guard outbox.append(envelope) else { finish(RemoteProtocolError.messageTooLarge); return }
		drain()
	}

	private func drain() {
		guard !sending, !closed, let envelope = outbox.popFirst() else { return }
		do {
			let data = try envelope.encoded()
			guard data.count <= RemoteProtocol.maximumMessageBytes else { throw RemoteProtocolError.messageTooLarge }
			sending = true
			let context = NWConnection.ContentContext(identifier: "json", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
			connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { [weak self] error in
				Task { @MainActor in
					guard let self else { return }
					self.sending = false
					if let error { self.finish(error) } else { self.drain() }
				}
			})
		} catch { finish(error) }
	}

	private func receive() {
		connection.receiveMessage { [weak self] data, context, _, error in
			Task { @MainActor in
				guard let self, !self.closed else { return }
				if let error { self.finish(error); return }
				let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
				switch metadata?.opcode {
				case .text:
					do { try self.onMessage?(RemoteEnvelope.decode(data ?? Data())) }
					catch { self.finish(error); return }
				case .close: self.close(); return
				case .ping, .pong: break
				default: self.finish(RemoteProtocolError.invalidMessage); return
				}
				self.receive()
			}
		}
	}

	/// Call periodically. A missing pong by the next heartbeat closes a stalled connection.
	public func heartbeat() {
		guard isReady, !closed else { return }
		guard !awaitingPong else { finish(RemoteProtocolError.disconnected); return }
		awaitingPong = true
		let metadata = NWProtocolWebSocket.Metadata(opcode: .ping)
		metadata.setPongHandler(.main) { [weak self] error in
			Task { @MainActor in
				if let error { self?.finish(error) } else { self?.awaitingPong = false }
			}
		}
		connection.send(content: nil, contentContext: .init(identifier: "ping", metadata: [metadata]), isComplete: true, completion: .idempotent)
	}

	public func close() {
		guard !closed else { return }
		let metadata = NWProtocolWebSocket.Metadata(opcode: .close)
		metadata.closeCode = .protocolCode(.normalClosure)
		connection.send(content: nil, contentContext: .init(identifier: "close", metadata: [metadata]), isComplete: true, completion: .contentProcessed { [connection] _ in connection.cancel() })
		finish(nil, cancel: false)
	}

	private func finish(_ error: (any Error)?, cancel: Bool = true) {
		guard !closed else { return }
		closed = true; isReady = false; outbox = .init()
		connection.stateUpdateHandler = nil
		if cancel { connection.cancel() }
		let onClose = onClose
		self.onReady = nil; self.onMessage = nil; self.onClose = nil
		onClose?(error)
	}

	deinit {
		// A normal close already owns cancellation in its send completion.
		if !closed { connection.cancel() }
	}
}
