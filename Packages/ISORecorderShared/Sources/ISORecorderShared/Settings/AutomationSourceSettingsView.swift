import Dependencies
import ProPresenter
import Sharing
import SwiftUI

struct AutomationSourceSettingsView: View {
	@Shared(.configuration) private var configuration

	var body: some View {
		ConfigurationAutomationSourceView(source: Binding($configuration).proPresenter)
	}
}

struct ConfigurationAutomationSourceView: View {
	@Binding var source: Configuration.ProPresenter

	@Dependency(\.proPresenter) private var proPresenter

	var body: some View {
		Form {
			Section("ProPresenter") {
				proPresenterSection
			}
		}
		.padding()
	}

	@ViewBuilder
	private var proPresenterSection: some View {
		Toggle(isOn: $source.enabled) {
			Text("Enabled")
		}

		Group {
			// TODO: NWBrowser dropdown
			TextField("Host", text: $source.host, prompt: Text("localhost"))
			TextField("Port", value: $source.port, format: .number.grouping(.never), prompt: Text("50001"))
				.frame(width: 100)
			if source.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
				Text("Enter a ProPresenter host.")
					.foregroundStyle(.red)
			} else if !(1 ... 65_535).contains(source.port) {
				Text("Enter a port from 1 through 65535.")
					.foregroundStyle(.red)
			}

			if let client = proPresenter.client {
				LabeledContent("Status") {
					ProPresenterStatusLabel(client: client)
				}
			}

			Toggle(isOn: $source.chopOnItem) {
				Text("Chop recording when playlist item changes")
			}

			Toggle(isOn: $source.startAndStopOnCapture) {
				Text("Automatically start and stop recording when capturing")
			}
		}
		.disabled(!source.enabled)
	}
}

// #Preview {
//	@Previewable @State var source = Configuration.AutomationSource.preview()
//
//	ConfigurationAutomationSourceView(source: $source)
// }
