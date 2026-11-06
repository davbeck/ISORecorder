import Foundation
import Network
@preconcurrency import NWHTTPServer

@MainActor
final class HTTPAutomationServer {
	private var server: HTTPServer?
	private let gateway: RecorderCommandGateway
	private let port: NWEndpoint.Port
	init(gateway: RecorderCommandGateway, port: UInt16) {
		self.gateway = gateway
		self.port = NWEndpoint.Port(rawValue: port)!
	}

	func start() async throws {
		guard server == nil else { return }
		let gateway = gateway
		let server = try HTTPServer(port: port, queue: .main) { request, response in
			Task {
				let result = await gateway.automation(method: request.method.rawValue, path: request.url)
				if result.status == 404 { response.writeHead(status: .notFound) }
				do { try response.sendJSON(result.json) }
				catch { log.error("Failed to send automation response", error) }
			}
		}
		let (ready, continuation) = AsyncThrowingStream<Void, any Error>.makeStream()
		server.onListen { _ in continuation.yield(); continuation.finish() }
		server.onError { _, error in
			log.error("HTTP automation server", error)
			continuation.finish(throwing: error)
		}
		self.server = server
		server.resume()
		for try await _ in ready {
			break
		}
	}

	func stop() { server?.suspend(); server = nil }
}
