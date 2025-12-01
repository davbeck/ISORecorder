import Dependencies
import NDI
import Sharing
import SwiftUI

struct ContentView: View {
	@Dependency(\.recordingManager) private var manager

	@Shared(.configuration) private var configuration

	var body: some View {
		VStack(alignment: .leading, spacing: 0) {
			ScrollView {
				VStack(spacing: 20) {
					ForEach(manager.sources, id: \.sourceID) { source in
						Text(source.name)
//						SourceView(
//							source: source,
//							recorder: manager.recorders[source.sourceID]
//						)
					}
				}
				.padding()
			}

			Divider()

			HStack {
				AvailableSpaceView(recordingDirectory: configuration.recordingDirectory)

				Spacer(minLength: 16)

				Text(configuration.recordingDirectory.path(percentEncoded: false))
					.foregroundStyle(.secondary)
					.truncationMode(.middle)
					.foregroundStyle(.secondary)

				Button {
					NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: configuration.recordingDirectory.path)
				} label: {
					Image(systemSymbol: .arrowRightCircleFill)
				}
				.buttonStyle(.link)
			}
			.lineLimit(1)
			.font(.footnote)
			.padding(.horizontal)
			.padding(.vertical, 5)
			.frame(minHeight: 26)
		}
		.toolbar {
			ToolbarItem(placement: .automatic) {
				Button {
					manager.isActive.toggle()
				} label: {
					if manager.isActive {
						Label("Stop", systemSymbol: .recordCircle)
							.foregroundStyle(Color.red)
					} else {
						Label("Start", systemSymbol: .recordCircle)
					}
				}
			}
		}
	}
}

#Preview {
	ContentView()
}
