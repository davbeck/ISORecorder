import Dependencies
import NDI
import ProPresenter
import SFSafeSymbols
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

public struct ContentView: View {
	@Dependency(\.recordingManager) private var manager
	@Dependency(\.proPresenter) private var proPresenter

	public init() {}

	public var body: some View {
		VStack(alignment: .leading, spacing: 0) {
			topBar()

			Divider()

			SourcesView(sources: manager.sources)
		}
	}

	@ViewBuilder
	fileprivate func topBar() -> some View {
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

			CurrentSectionBar()

			Divider()

			Spacer()

			VStack(alignment: .trailing) {
				HStack {
					Text(manager.recordingDirectory.path(percentEncoded: false))
						.foregroundStyle(.secondary)
						.truncationMode(.middle)
						.foregroundStyle(.secondary)

					Button {
						NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: manager.recordingDirectory.path)
					} label: {
						Image(systemSymbol: .arrowRightCircleFill)
					}
					.buttonStyle(.link)
				}

				if manager.isUsingFallbackRecordingDirectory {
					Label("Preferred destination unavailable; using default", systemSymbol: .exclamationmarkCircleFill)
						.foregroundStyle(.orange)
				}

				AvailableSpaceView(recordingDirectory: manager.recordingDirectory)
			}
			.lineLimit(1)
			.padding()
		}
		.fixedSize(horizontal: false, vertical: true)
	}
}

#Preview {
	ContentView()
		.frame(width: 1024, height: 600)
		.preferredColorScheme(.dark)
}
