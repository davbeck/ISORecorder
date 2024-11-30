import SwiftUI

@main
struct MulticamDashboardApp: App {
	@State var configurationManager = ConfigurationManager(directory: .configDirectory)

	var body: some Scene {
		Window("Multicam Dashboard", id: "multicam-dashboard") {
			ContentView()
				.environment(configurationManager)
				.task {
					await configurationManager.load()
				}
		}
	}
}
