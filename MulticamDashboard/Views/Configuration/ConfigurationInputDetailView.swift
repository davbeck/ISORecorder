import MulticamDashboardShared
import SwiftUI

struct ConfigurationInputDetailView: View {
	@Binding var input: Configuration.Input

	@State private var finder = NDIFindManager()

	var body: some View {
		Form {
			TextField("Name", text: $input.name)

			// Input type would go here

			HStack {
				TextField("Source name", text: $input.ndiSourceName)

				Menu {
					if (finder?.sources ?? []).isEmpty {
						Text("No sources found")
					}

					ForEach(finder?.sources ?? [], id: \.self) { source in
						Button {
							input.ndiSourceName = source.name
						} label: {
							Text(source.name)
						}
					}
				} label: {
					Image(systemSymbol: .magnifyingglass)
				}
				.buttonStyle(.borderless)
			}

			#if DEBUG
				NDIPreviewView(name: input.ndiSourceName)
			#endif
		}
		.padding()
		.navigationTitle("Input")
		.task {
			await finder?.start()
		}
	}
}

#Preview {
	@Previewable @State var input = Configuration.Input.preview()

	ConfigurationInputDetailView(input: $input)
}
