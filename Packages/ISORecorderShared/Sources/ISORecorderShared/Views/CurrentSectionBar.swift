import Dependencies
import ProPresenter
import SFSafeSymbols
import SwiftUI

struct CurrentSectionBar: View {
	@Dependency(\.recordingManager) private var manager
	@Dependency(\.proPresenter) private var proPresenter

	@State private var isRenamePresented = false
	@State private var newName: String = ""

	var body: some View {
		HStack(spacing: 50) {
			VStack(alignment: .leading) {
				HStack {
					Button {
						isRenamePresented = true
					} label: {
						Label("Name current section", systemSymbol: .squareAndPencil)
							.labelStyle(.iconOnly)
					}
					.foregroundStyle(.secondary)
					.buttonStyle(.plain)

					if manager.currentItemName.isEmpty {
						Text("No section name set")
							.foregroundStyle(.tertiary)
					} else {
						Text(manager.currentItemName)
					}
				}

				if let client = proPresenter.client {
					LabeledContent(client.baseURL.formatted(.url.scheme(.never).host().port(.always))) {
						ProPresenterStatusLabel(client: client)
							.labelStyle(.iconOnly)
					}
					.font(.footnote)
				}
			}

			Button {
				manager.chop()
			} label: {
				Label("Chop", systemSymbol: .scissors)
			}
			.disabled(!manager.isActive)
		}
		.padding()
		.alert("Rename current section", isPresented: $isRenamePresented) {
			TextField("Name", text: $newName)

			Button("Cancel", role: .cancel) {}
			Button("Save", action: {
				manager.currentItemName = newName
			})
		} message: {}
	}
}

#Preview {
	CurrentSectionBar()
		.frame(width: 500)
		.preferredColorScheme(.dark)
}
