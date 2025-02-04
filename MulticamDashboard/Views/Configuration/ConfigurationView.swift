import Foundation
import MulticamDashboardShared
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
						Text(input.name)
					}
				}

				Section("Outputs") {
					ForEach(configurationManager.configuration.outputs) { output in
						Text(output.displayName)
					}
				}

				Section("Automation") {
					ForEach(configurationManager.configuration.automationSources) { source in
						Text("ProPresenter")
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

						Button {
							let source = configurationManager.newProPresenter()
							self.selectionID = source.id
						} label: {
							Text("ProPresenter")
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
			ScrollView {
				if let selectionID {
					if let input = Binding(Bindable(configurationManager)[input: selectionID]) {
						ConfigurationInputDetailView(input: input)
					} else if let output = Binding(Bindable(configurationManager)[output: selectionID]) {
						ConfigurationOutputDetailView(output: output)
					} else if let source = Binding(Bindable(configurationManager)[automationSource: selectionID]) {
						ConfigurationAutomationSourceView(source: source)
					}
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
