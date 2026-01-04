import Dependencies
import NDI
import Sharing
import SwiftUI

struct InterfaceButtonStyle: ButtonStyle {
	func makeBody(configuration: ButtonStyleConfiguration) -> some View {
		configuration.label
			.padding()
			.contentShape(Rectangle())
	}
}

extension ButtonStyle where Self == InterfaceButtonStyle {
	static var interface: Self { .init() }
}

struct ContentView: View {
	@Dependency(\.recordingManager) private var manager

	@Shared(.configuration) private var configuration

	var body: some View {
		VStack(alignment: .leading, spacing: 0) {
			HStack(spacing: 0) {
				Button {
					manager.isActive.toggle()
				} label: {
					Label(manager.isActive ? "Stop" : "Start", systemSymbol: .recordCircle)
						.foregroundStyle(manager.isActive ? Color.red : Color.primary)
						.padding(.horizontal)
				}
				.labelStyle(.iconOnly)
				.buttonStyle(.interface)
				.font(.largeTitle)
				.imageScale(.large)
				
				Divider()
			}
			.fixedSize(horizontal: false, vertical: true)

			Divider()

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
	}
}

#Preview {
	ContentView()
}
