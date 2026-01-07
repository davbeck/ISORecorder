import Dependencies
import ISORecorderShared
import IssueReporting
import Sentry
import ServiceManagement
import SFSafeSymbols
import Sharing
import SwiftUI

@main
struct ISORecorderApp: App {
	@Environment(\.openWindow) private var openWindow
	@Dependency(\.recordingManager) private var manager
	@Dependency(\.remoteControlServer) private var remoteControlServer

	@Shared(.configuration) private var configuration

	@Shared(.feature(.remoteControlServer)) private var remoteControlServerEnabled

	init() {
		SentrySDK.start { options in
			options.dsn = "https://556891b6c6d541e1e449cb3db6c66b6b@o4504271598583808.ingest.us.sentry.io/4509109948186624"
//					options.debug = true // Enabled debug when first installing is always helpful
			options.sendDefaultPii = true
		}

		Task { [manager] in
			await manager.start()
		}

		if remoteControlServerEnabled {
			Task { [remoteControlServer] in
				await remoteControlServer.start()
			}
		}

//			do {
//				try SMAppService.mainApp.register()
//			} catch {
//				reportIssue("failed to register app service: \(error)")
//			}
	}

	var body: some Scene {
		Window("ISO Recorder", id: "main") {
			ContentView()
				.preferredColorScheme(.dark)
				.windowFullScreenBehavior(.enabled)
		}
		.defaultWindowPlacement { content, context in
			WindowPlacement(.center, size: CGSize(width: 1024, height: 600))
		}

		MenuBarExtra {
			Section {
				Button("Open ISO Recorder") {
					openWindow(id: "main")
				}

				Button("Open Recordings Directory") {
					NSWorkspace.shared.selectFile(
						nil,
						inFileViewerRootedAtPath: configuration.recordingDirectory.path(percentEncoded: false)
					)
				}
			}

			Section {
				if manager.isActive {
					Button("Stop Recording") {
						manager.isActive = false
					}
				} else {
					Button("Start Recording") {
						manager.isActive = true
					}
				}
			}

			Button("Quit") {
				NSApplication.shared.terminate(nil)
			}
		} label: {
			MenuBarIcon(isActive: manager.isActive)
		}

		Settings {
			SettingsView()
		}
	}
}
