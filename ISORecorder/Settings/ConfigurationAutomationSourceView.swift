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

	@State private var client: ProPresenterClient?

	var body: some View {
		Form {
			Toggle(isOn: $source.enabled) {
				Text("Enabled")
			}
			
			Group {
				// TODO: NWBrowser dropdown
				
				Section("Connection") {
					connectionSection
				}
				
				Section("Options") {
					optionsSection
				}
			}
			.disabled(!source.enabled)
		}
		.padding()
		.task(id: source.url) {
			guard let url = source.url else {
				self.client = nil
				return
			}
			guard self.client?.baseURL != url else { return }

			let client = ProPresenterClient(baseURL: url)
			self.client = client

			await client.watchUpdates()
		}
	}
	
	@ViewBuilder
	private var connectionSection: some View {
		TextField("Host", text: $source.host, prompt: Text("localhost"))
		TextField("Port", value: $source.port, format: .number.grouping(.never), prompt: Text("50001"))
			.frame(width: 100)
		
		if let client {
			LabeledContent("Status") {
				HStack {
					Group {
						switch client.watchStatus {
						case .waiting:
							Circle().fill(Color.orange)
								.help("Waiting to connect")
						case .watching:
							Circle().fill(Color.green)
								.help("Connected")
						case let .failed(error):
							Circle().fill(Color.red)
								.help(error.localizedDescription)
						}
					}
					.frame(width: 12, height: 12)
					
					switch client.watchStatus {
					case .waiting:
						Text("Waiting to connect")
					case .watching:
						Text("Connected")
					case let .failed(error):
						Text(error.localizedDescription)
					}
				}
				.foregroundStyle(.secondary)
			}
		}
	}
	
	@ViewBuilder
	private var optionsSection: some View {
		Toggle(isOn: $source.chopOnItem) {
			Text("Chop recording when playlist item changes")
		}
		
		Toggle(isOn: $source.startAndStopOnCapture) {
			Text("Automatically start and stop recording when capturing")
		}
	}
}

// #Preview {
//	@Previewable @State var source = Configuration.AutomationSource.preview()
//
//	ConfigurationAutomationSourceView(source: $source)
// }
