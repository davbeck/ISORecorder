import ISORemoteFeature
import SwiftUI

@main
struct ISORemoteApp: App {
	@Environment(\.scenePhase) private var scenePhase
	@State private var model = RemoteRecorderModel()

	var body: some Scene {
		mainWindow
		#if os(macOS)
			Window("Recorder Logs", id: "remote-logs") {
				RemoteLogsView(model: model).frame(minWidth: 540, minHeight: 300)
			}
			.defaultSize(width: 900, height: 550)
		#endif
	}

	private var mainWindow: some Scene {
		WindowGroup {
			RemoteRecorderView(model: model)
				.task { model.setForeground(scenePhase != .background) }
				.onChange(of: scenePhase) { _, phase in model.setForeground(phase != .background) }
		}
		#if os(macOS)
		.defaultSize(width: 1100, height: 720)
		.commands { RemoteRecorderCommands(model: model) }
		#endif
	}
}
