import MulticamDashboardShared
import SwiftUI

struct ConfigurationOutputDetailView: View {
	@Binding var output: Configuration.Output

	var body: some View {
		Form {
			TextField("Name", text: $output.name)

			Spacer()

			HStack {
				Button {
					// delete how?
				} label: {
					Image(systemSymbol: .trash)
				}

				Spacer()
			}
		}
		.padding()
		.navigationTitle("Output")
	}
}

#Preview {
	@Previewable @State var output = Configuration.Output.preview()

	ConfigurationOutputDetailView(output: $output)
}
