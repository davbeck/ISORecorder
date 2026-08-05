import AVFoundation
import NDI
import SFSafeSymbols
import Sharing
import SwiftUI

struct SourceList: View {
	@Shared(.configuration) private var configuration

	@State private var selection: Source.ID?
	@State private var showingAddSheet = false

	var body: some View {
		// Left column: Source list
		VStack {
			HStack {
				List(selection: $selection) {
					ForEach(configuration.sources) { source in
						SourceRow(source: source, isConnected: isConnected(source))
							.tag(source.id)
					}
					.onMove(perform: moveSource)
				}
				.listStyle(.bordered)
				.frame(width: 200)

				// Right column: Source details
				Box {
					if let selectedID = selection {
						SourceDetailView(id: selectedID)
					} else {
						ContentUnavailableView {
							Label("No Source Selected", systemSymbol: .videoSlash)
						} description: {
							Text("Select a source from the list to view its details.")
						}
						.frame(minWidth: 300, maxWidth: .infinity, alignment: .center)
					}
				}
			}

			// Add/Remove toolbar
			HStack(spacing: 0) {
				ControlGroup {
					Menu {
						AddSourceSheet(onAdd: self.addSource)
					} label: {
						Image(systemSymbol: .plus)
					}

					Button(action: deleteSelectedSource) {
						Image(systemSymbol: .minus)
					}
					.disabled(selection == nil)
				}

				Spacer()
			}
		}
		.padding()
	}

	// MARK: - Helper Methods

	private func isConnected(_ source: Source) -> Bool {
		switch source.connectionType {
		case let .ndi(name):
			return NDIFindManager.shared?.sources.contains { $0.name == name } ?? false
		case let .videoDevice(id, audioID):
			let hasVideoDevice = AVCaptureDevice(uniqueID: id)?.hasMediaType(.video) == true
			let hasAudioDevice = audioID.map {
				AVCaptureDevice(uniqueID: $0)?.hasMediaType(.audio) == true
			} ?? true
			return hasVideoDevice && hasAudioDevice
		case let .audioDevice(id):
			return AVCaptureDevice(uniqueID: id)?.hasMediaType(.audio) == true
		}
	}

	// MARK: - Actions

	private func addSource(_ source: Source) {
		$configuration.withLock { $0.sources.append(source) }
		selection = source.id
	}

	private func moveSource(from source: IndexSet, to destination: Int) {
		$configuration.withLock { $0.sources.move(fromOffsets: source, toOffset: destination) }
	}

	private func deleteSelectedSource() {
		guard let selectedID = selection else { return }
		selection = nil
		$configuration.withLock { config in
			config.sources.removeAll { $0.id == selectedID }
		}
	}
}

#Preview {
	SourceList()
		.frame(width: 800, height: 400)
}
