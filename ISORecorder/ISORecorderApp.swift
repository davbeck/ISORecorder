import ServiceManagement
import SwiftUI
import SFSafeSymbols
import IssueReporting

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
			Button("ISO Recorder") {
				openWindow(id: "main")
			}
			
			Button("Quit") {
				NSApplication.shared.terminate(nil)
			}
			
			if manager.isActive {
				Section {
					Text("Recording...")
				}
			}
		} label: {
			Image(systemSymbol: .recordCircle)
		}
		
		Window("ISO Recorder", id: "main") {
			ContentView()
		}
	}
}
