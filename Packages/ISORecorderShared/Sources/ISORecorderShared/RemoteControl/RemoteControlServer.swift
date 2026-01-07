import Dependencies
import Foundation
import Network
@preconcurrency import NWHTTPServer

public protocol RemoteControlServerProtocol: Sendable {
	func start() async
	var port: UInt16 { get }
}

public actor RemoteControlServer: RemoteControlServerProtocol {
	@ObservationIgnored
	@Dependency(\.recordingManager) private var recordingManager

	public let port: UInt16 = 8765

	private var server: HTTPServer?

	public var isRunning: Bool {
		server != nil
	}

	public init() {}

	public func start() {
		guard server == nil else { return }

		do {
			let httpPort = NWEndpoint.Port(integerLiteral: port)
			server = try HTTPServer(port: httpPort, queue: .main) { [weak self] request, response in
				guard let self else {
					response.writeHead(status: .serverError)
					response.end()
					return
				}

				Task {
					await self.handleRequest(request, response: response)
				}
			}

			server?.onListen { [port] _ in
				log.info("Remote control server listening on port \(port)")
			}

			server?.onError { _, error in
				log.error("Remote control server error: \(error)")
			}

			server?.resume()
		} catch {
			log.error("Failed to start remote control server: \(error)")
		}
	}

	private func handleRequest(_ request: IncomingMessage, response: ServerResponse) async {
		let path = request.url
		let method = request.method

		log.debug("Remote control: \(method.rawValue) \(path)")

		switch (method, path) {
		case (.GET, "/recording/status"):
			await handleStatus(response: response)

		case (.PUT, "/recording/start"):
			await handleStart(response: response)

		case (.PUT, "/recording/stop"):
			await handleStop(response: response)

		default:
			handleNotFound(response: response)
		}
	}

	private func handleStatus(response: ServerResponse) async {
		let isActive = await recordingManager.isActive
		let sources = await recordingManager.sources.map(\.name)

		let result: [String: Any] = [
			"success": true,
			"isActive": isActive,
			"sources": sources,
		]

		do {
			try response.sendJSON(result)
		} catch {
			log.error("Failed to send status response: \(error)")
		}
	}

	private func handleStart(response: ServerResponse) async {
		await recordingManager.setActive(true)

		let result: [String: Any] = [
			"success": true,
			"isActive": true,
		]

		do {
			try response.sendJSON(result)
		} catch {
			log.error("Failed to send start response: \(error)")
		}
	}

	private func handleStop(response: ServerResponse) async {
		await recordingManager.setActive(false)

		let result: [String: Any] = [
			"success": true,
			"isActive": false,
		]

		do {
			try response.sendJSON(result)
		} catch {
			log.error("Failed to send stop response: \(error)")
		}
	}

	private func handleNotFound(response: ServerResponse) {
		response.writeHead(status: .notFound)
		do {
			try response.sendJSON([
				"success": false,
				"error": "Not found",
			])
		} catch {
			log.error("Failed to send not found response: \(error)")
		}
	}
}

@MainActor
final class RemoteControlServerMock: RemoteControlServerProtocol {
	let port: UInt16 = 0

	nonisolated init() {}

	func start() {}
}

enum RemoteControlServerDependencyKey: DependencyKey {
	static var liveValue: RemoteControlServerProtocol {
		RemoteControlServer()
	}

	static var previewValue: RemoteControlServerProtocol {
		RemoteControlServerMock()
	}

	static var testValue: RemoteControlServerProtocol {
		RemoteControlServerMock()
	}
}

public extension DependencyValues {
	var remoteControlServer: RemoteControlServerProtocol {
		get { self[RemoteControlServerDependencyKey.self] }
		set { self[RemoteControlServerDependencyKey.self] = newValue }
	}
}
