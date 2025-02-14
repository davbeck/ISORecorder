import IssueReporting
import ServiceManagement
import SFSafeSymbols
import SwiftUI

@main
struct ISORecorderApp: App {
	@Environment(\.openWindow) private var openWindow

	let manager = RecordingManager()

	init() {
		manager.start()

		do {
			try SMAppService.mainApp.register()
		} catch {
			reportIssue("failed to register app service: \(error)")
		}
	}

	var body: some Scene {
		MenuBarExtra {
			Section {
				Button("Open ISO Recorder") {
					openWindow(id: "main")
				}

				Button("Open Recordings Directory") {
					NSWorkspace.shared.selectFile(
						nil,
						inFileViewerRootedAtPath: URL.moviesDirectory.appending(component: "Recordings").path(percentEncoded: false)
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
			Image(systemSymbol: .recordCircle)
		}

		Window("ISO Recorder", id: "main") {
			ContentView()
		}
	}
}
