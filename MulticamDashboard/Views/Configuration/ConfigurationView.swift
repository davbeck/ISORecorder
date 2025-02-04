import Foundation
import MulticamDashboardShared
import SFSafeSymbols
import Sharing
import SwiftUI

struct ConfigurationView: View {
	@Shared(.configuration) private var configuration

	@State private var selectionID: UUID?

	var body: some View {
		NavigationSplitView {
			List(selection: $selectionID) {
				Section("Inputs") {
					ForEach(configuration.inputs) { input in
						Text(input.name)
					}
				}

				Section("Outputs") {
					ForEach(configuration.outputs) { output in
						Text(output.displayName)
					}
				}

				Section("Automation") {
					ForEach(configuration.automationSources) { source in
						Text("ProPresenter")
					}
				}
			}
			.toolbar {
				ToolbarItemGroup(placement: .primaryAction) {
					Spacer()

					Menu {
						Button {
							let input = $configuration.withLock { $0.newInput() }
							self.selectionID = input.id
						} label: {
							Text("New Input")
						}
						Button {
							let output = $configuration.withLock { $0.newOutput() }
							self.selectionID = output.id
						} label: {
							Text("New Output")
						}

						Button {
							let source = $configuration.withLock { $0.newProPresenter() }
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
			detail
		}
		.navigationSplitViewStyle(.balanced)
	}

	var detail: some View {
		ScrollView {
			if let selectionID {
				if let input = Binding(Binding($configuration)[input: selectionID]) {
					ConfigurationInputDetailView(input: input)
				} else if let output = Binding(Binding($configuration)[output: selectionID]) {
					ConfigurationOutputDetailView(output: output)
				} else if let source = Binding(Binding($configuration)[automationSource: selectionID]) {
					ConfigurationAutomationSourceView(source: source)
				}
			}
		}
	}
}

#Preview {
	ConfigurationView()
}
