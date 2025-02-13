import ServiceManagement
import SwiftUI
import SFSafeSymbols

@main
struct ISORecorderApp: App {
	@Environment(\.openWindow) private var openWindow
	
	let manager = RecordingManager()
	
	init() {
		manager.start()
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
