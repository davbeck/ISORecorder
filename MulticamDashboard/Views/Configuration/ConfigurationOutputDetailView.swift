import SwiftUI

struct ConfigurationOutputDetailView: View {
	@Binding var output: Configuration.Output

	var body: some View {
		Form {
			TextField("Name", text: $output.name)
		}
		.padding()
	}
}

#Preview {
	@Previewable @State var output = Configuration.Output.preview()

	ConfigurationOutputDetailView(output: $output)
}
