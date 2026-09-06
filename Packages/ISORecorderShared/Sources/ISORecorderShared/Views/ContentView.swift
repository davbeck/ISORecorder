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

			SourcesView(sources: manager.sources, isRecording: manager.isActive)
		}
	}

	@ViewBuilder
	func topBar() -> some View {
		HStack(spacing: 0) {
			Button {
				Task { await recordingButtonTapped() }
			} label: {
				ZStack {
					Image(systemSymbol: .recordCircle)
						.foregroundStyle(manager.isActive ? Color.red : Color.primary)
						.opacity(manager.isStartingRecording || manager.isStoppingRecording ? 0 : 1)

					if manager.isStartingRecording || manager.isStoppingRecording {
						ProgressView()
							.controlSize(.small)
					}
				}
				.padding(.horizontal)
			}
			.buttonStyle(.interface)
			.font(.largeTitle)
			.imageScale(.large)
			.disabled(manager.isStartingRecording || manager.isStoppingRecording)
			.accessibilityLabel(recordingButtonLabel)
			.help(recordingButtonLabel)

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

				if manager.shouldShowFallbackRecordingDirectoryWarning {
					HStack(spacing: 6) {
						Image(systemName: "exclamationmark.triangle.fill")
							.foregroundStyle(Color(nsColor: .systemYellow))
							.accessibilityHidden(true)

						Text("Saving to the default recording folder")
					}
				}

				AvailableSpaceView(recordingDirectory: manager.recordingDirectory)
			}
			.lineLimit(1)
			.padding()
		}
		.fixedSize(horizontal: false, vertical: true)
	}

	private var recordingButtonLabel: String {
		if manager.isStartingRecording {
			"Starting Recording"
		} else if manager.isStoppingRecording {
			"Stopping Recording"
		} else if manager.isActive {
			"Stop Recording"
		} else {
			"Start Recording"
		}
	}

	private func recordingButtonTapped() async {
		await manager.setActive(!manager.isActive)
	}
}

#Preview {
	ContentView()
		.frame(width: 1024, height: 600)
		.preferredColorScheme(.dark)
}
