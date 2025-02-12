import MulticamDashboardShared
import NDI
import SwiftUI

struct ConfigurationInputDetailView: View {
	@Binding var input: Configuration.Input

	@State private var finder = NDIFindManager.shared

	var body: some View {
		Form {
			TextField("Name", text: $input.name)

			// Input type would go here

			HStack {
				TextField("Source name", text: $input.ndiSourceName)

				Menu {
					if let finder {
						if (finder.sources).isEmpty {
							Text("No sources found")
						}

						ForEach(finder.sources, id: \.self) { source in
							Button {
								input.ndiSourceName = source.name
							} label: {
								Text(source.name)
							}
						}
					} else {
						Text("NDI Unavailable")
					}
				} label: {
					Image(systemSymbol: .magnifyingglass)
				}
				.buttonStyle(.borderless)
			}

			ZStack {
				if !input.ndiSourceName.isEmpty {
					NDIView(player: NDIPlayer.player(for: input.ndiSourceName))
				}

				Color.black
			}
			.aspectRatio(CGSize(width: 16, height: 9), contentMode: .fit)

			Toggle("ISO Recording", isOn: $input.enableISORecording)
		}
		.padding()
		.navigationTitle("Input")
	}
}

#Preview {
	@Previewable @State var input = Configuration.Input.preview()

	ConfigurationInputDetailView(input: $input)
}
