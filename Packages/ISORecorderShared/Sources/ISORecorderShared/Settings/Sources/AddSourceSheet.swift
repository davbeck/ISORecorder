import AVFoundation
import NDI
import SFSafeSymbols
import Sharing
import SwiftUI

struct AddSourceSheet: View {
	let onAdd: (Source) -> Void

	@State private var finder = NDIFindManager.shared
	@State private var videoDiscoverySession = AVCaptureDevice.DiscoverySession(
		deviceTypes: [
			.builtInWideAngleCamera,
			.continuityCamera,
			.deskViewCamera,
			.external,
		],
		mediaType: .video,
		position: .unspecified,
	)
	@State private var audioDiscoverySession = AVCaptureDevice.DiscoverySession(
		deviceTypes: [.microphone],
		mediaType: .audio,
		position: .unspecified,
	)

	@Shared(.configuration) private var configuration

	var body: some View {
		if !availableVideoDevices.isEmpty {
			Section("Cameras") {
				ForEach(availableVideoDevices, id: \.uniqueID) { device in
					Button {
						onAdd(.videoDevice(device))
					} label: {
						Text(device.localizedName)
					}
				}
			}
		}

		if !availableAudioDevices.isEmpty {
			Section("Audio Inputs") {
				ForEach(availableAudioDevices, id: \.uniqueID) { device in
					Button {
						onAdd(.audioDevice(device))
					} label: {
						Text(device.localizedName)
					}
				}
			}
		}

		if !availableNDISources.isEmpty {
			Section("NDI Sources") {
				ForEach(availableNDISources) { source in
					Button {
						onAdd(.ndi(source.name))
					} label: {
						Text(source.name)
					}
				}
			}
		}

		if availableVideoDevices.isEmpty && availableAudioDevices.isEmpty && availableNDISources.isEmpty {
			Text("No devices available")
		}
	}

	// MARK: - Computed Properties

	private var availableVideoDevices: [AVCaptureDevice] {
		videoDiscoverySession.devices.filter { device in
			!configuration.sources.contains { source in
				if case let .videoDevice(id) = source.connectionType {
					return id == device.uniqueID
				}
				return false
			}
		}
	}

	private var availableAudioDevices: [AVCaptureDevice] {
		audioDiscoverySession.devices.filter { device in
			!configuration.sources.contains { source in
				if case let .audioDevice(id) = source.connectionType {
					return id == device.uniqueID
				}
				return false
			}
		}
	}

	private var availableNDISources: [NDISource] {
		(finder?.sources ?? []).filter { ndiSource in
			!configuration.sources.contains { source in
				if case let .ndi(name) = source.connectionType {
					return name == ndiSource.name
				}
				return false
			}
		}
	}
}
