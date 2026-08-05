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
						onAdd(
							.videoDevice(
								device,
								audioDevice: pairedAudioDevice(for: device),
							),
						)
					} label: {
						VStack(alignment: .leading) {
							Text(device.localizedName)
							if let audioDevice = pairedAudioDevice(for: device) {
								Text("Audio: \(audioDevice.localizedName)")
									.font(.caption)
									.foregroundStyle(.secondary)
							}
						}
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
			!configuration.sources.contains {
				$0.connectionType.videoDeviceID == device.uniqueID
			}
		}
	}

	private var availableAudioDevices: [AVCaptureDevice] {
		audioDiscoverySession.devices.filter { device in
			!configuration.sources.contains {
				$0.connectionType.audioDeviceID == device.uniqueID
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

	private func pairedAudioDevice(for videoDevice: AVCaptureDevice) -> AVCaptureDevice? {
		let audioDeviceIsAvailable = !configuration.sources.contains {
			$0.connectionType.audioDeviceID == videoDevice.uniqueID
		}
		if videoDevice.hasMediaType(.audio), audioDeviceIsAvailable {
			return videoDevice
		}

		if let sameDevice = availableAudioDevices.first(where: { $0.uniqueID == videoDevice.uniqueID }) {
			return sameDevice
		}

		let videoDevices = availableVideoDevices
		let audioDevices = availableAudioDevices
		guard
			let videoIndex = videoDevices.firstIndex(where: {
				$0.uniqueID == videoDevice.uniqueID
			}),
			let matchIndex = AVDeviceNameMatcher.mutuallyUniqueBestMatchIndex(
				forDeviceAt: videoIndex,
				in: videoDevices.map(\.localizedName),
				among: audioDevices.map(\.localizedName),
			)
		else { return nil }

		return audioDevices[matchIndex]
	}
}
