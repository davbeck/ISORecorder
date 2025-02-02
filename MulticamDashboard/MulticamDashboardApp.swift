import MulticamDashboardShared
import ServiceManagement
import SwiftUI

@main
struct MulticamDashboardApp: App {
	@State var configurationManager = ConfigurationManager.liveValue

	init() {
		do {
			let loginItem = SMAppService.loginItem(identifier: "co.davidbeck.MulticamDashboardHelper")
			try loginItem.register()
		} catch {
			print("loginItem.register()", error)
		}
	}

	var body: some Scene {
		Window("Multicam Dashboard", id: "multicam-dashboard") {
			ContentView()
				.environment(configurationManager)
				.task {
					do {
						try await configurationManager.load()
					} catch {
						assertionFailure("failed to load config: \(error)")
					}
				}
		}
	}
}
