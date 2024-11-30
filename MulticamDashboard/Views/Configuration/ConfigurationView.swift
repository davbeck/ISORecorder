import SFSafeSymbols
import SwiftUI

struct ConfigurationView: View {
	@Environment(ConfigurationManager.self) private var configurationManager

	@State private var selectionID: UUID?

	var body: some View {
		NavigationSplitView {
			List(selection: $selectionID) {
				Section("Inputs") {
					ForEach(configurationManager.configuration.inputs) { input in
						Text(input.displayName)
					}
				}

				Section("Outputs") {
					ForEach(configurationManager.configuration.outputs) { output in
						Text(output.displayName)
					}
				}
			}
			.toolbar {
				ToolbarItemGroup(placement: .primaryAction) {
					Spacer()

					Menu {
						Button {
							let input = configurationManager.newInput()
							self.selectionID = input.id
						} label: {
							Text("New Input")
						}
						Button {
							let output = configurationManager.newOutput()
							self.selectionID = output.id
						} label: {
							Text("New Output")
						}
					} label: {
						Image(systemSymbol: .plus)
					}
					.menuIndicator(.hidden)
				}
			}
			.toolbar(removing: .sidebarToggle)
			.navigationSplitViewColumnWidth(min: 200, ideal: 200)
		} detail: {
			if let selectionID {
				if let input = Binding(Bindable(configurationManager)[input: selectionID]) {
					ConfigurationInputDetailView(input: input)
				} else if let output = Binding(Bindable(configurationManager)[output: selectionID]) {
					ConfigurationOutputDetailView(output: output)
				}
			}
		}
		.navigationSplitViewStyle(.balanced)
	}
}

#Preview {
	ConfigurationView()
		.environment(ConfigurationManager.preview)
}
