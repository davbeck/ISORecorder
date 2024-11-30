import SwiftUI

struct ConfigurationInputDetailView: View {
	@Binding var input: Configuration.Input

	var body: some View {
		Form {
			TextField("Name", text: $input.name)
		}
		.padding()
	}
}

#Preview {
	@Previewable @State var input = Configuration.Input.preview()

	ConfigurationInputDetailView(input: $input)
}
