import Foundation
import Network
@preconcurrency import NWHTTPServer

actor HTTPAutomationServer {
	private var server: HTTPServer?
	private let gateway: RecorderCommandGateway
	init(gateway: RecorderCommandGateway) { self.gateway = gateway }
	func start() throws {
		guard server == nil else { return }
		let gateway = gateway
		let server = try HTTPServer(port: 8765, queue: .main) { request, response in
			Task {
				let result = await gateway.automation(method: request.method.rawValue, path: request.url)
				if result.status == 404 { response.writeHead(status: .notFound) }
				do { try response.sendJSON(result.json) }
				catch { log.error("Failed to send automation response", error) }
			}
		}
		server.onError { _, error in log.error("HTTP automation server", error) }
		server.resume()
		self.server = server
	}

	func stop() { server?.suspend(); server = nil }
}
