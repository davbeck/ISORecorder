import MulticamDashboardShared
import ProPresenter
import SwiftUI

struct ConfigurationAutomationSourceView: View {
	@Binding var source: Configuration.AutomationSource

	@State private var client: ProPresenterClient?

	var body: some View {
		Form {
			HStack {
				TextField("Host", text: $source.host)
				TextField("Port", value: $source.port, format: .number.grouping(.never), prompt: Text("50001"))
					.frame(width: 100)

				if let client {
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
				}
			}

			Spacer()
		}
		.padding()
		.navigationTitle("ProPresenter Network")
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
}

#Preview {
	@Previewable @State var source = Configuration.AutomationSource.preview()

	ConfigurationAutomationSourceView(source: $source)
}
