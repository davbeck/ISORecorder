import Dependencies
import Foundation
import ISORecorderProtocol

@MainActor
final class RecorderCommandGateway {
	@Dependency(\.recordingManager) private var manager
	nonisolated init() {}
	func execute(_ command: RemoteCommand) async -> CommandResult {
		switch command {
		case let .setRecordingActive(active):
			await manager.setActive(active)
			guard manager.isActive == active else { return .init(error: "The recording transition didn’t complete.") }
		case let .setSectionName(name): manager.currentItemName = name
		case .chop: manager.chop()
		case .requestSnapshot, .subscribeLogs, .unsubscribeLogs: break
		}
		return .init()
	}

	func automation(method: String, path: String) async -> AutomationResponse {
		switch (method, path) {
		case ("GET", "/recording/status"):
			return .init(status: 200, success: true, isActive: manager.isActive, sources: manager.sources.map(\.name))
		case ("PUT", "/recording/start"):
			_ = await execute(.setRecordingActive(true))
			return .init(status: 200, success: true, isActive: true)
		case ("PUT", "/recording/stop"):
			_ = await execute(.setRecordingActive(false))
			return .init(status: 200, success: true, isActive: false)
		default:
			return .init(status: 404, success: false, error: "Not found")
		}
	}
}

struct AutomationResponse: Encodable, Equatable {
	var status: Int
	var success: Bool
	var isActive: Bool?
	var sources: [String]?
	var error: String?

	var json: [String: Any] {
		var result: [String: Any] = ["success": success]
		if let isActive { result["isActive"] = isActive }
		if let sources { result["sources"] = sources }
		if let error { result["error"] = error }
		return result
	}
}
