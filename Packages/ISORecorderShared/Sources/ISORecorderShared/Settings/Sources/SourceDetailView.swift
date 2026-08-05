import AVFoundation
import Dependencies
import NDI
import SFSafeSymbols
import Sharing
import SwiftUI

@MainActor
final class SourceDetailCoordinator {
	@Shared(.configuration) private var configuration
	@Dependency(\.recordingManager) private var recordingManager

	let id: Source.ID

	init(id: Source.ID) {
		self.id = id
	}

	var source: Source? {
		configuration.sources[id: id]
	}

	var defaultName: String {
		configuration.sources[id: id]?.defaultName ?? ""
	}

	var customName: String {
		get {
			configuration.sources[id: id]?.customName ?? ""
		}
		set {
			$configuration.withLock {
				$0.sources[id: id]?.customName = newValue
			}
		}
	}

	var videoCodec: VideoEncodingConfig.Codec {
		get {
			configuration.sources[id: id]?.videoEncodingConfig.codec ?? .h264
		}
		set {
			$configuration.withLock {
				$0.sources[id: id]?.videoEncodingConfig.codec = newValue
			}
		}
	}

	var quality: VideoEncodingConfig.Quality {
		get {
			configuration.sources[id: id]?.videoEncodingConfig.quality ?? .default
		}
		set {
			$configuration.withLock {
				$0.sources[id: id]?.videoEncodingConfig.quality = newValue
			}
		}
	}

	var audioFormat: AudioEncodingConfig.Format {
		get {
			configuration.sources[id: id]?.audioEncodingConfig.format ?? .default
		}
		set {
			$configuration.withLock {
				$0.sources[id: id]?.audioEncodingConfig.format = newValue
			}
		}
	}

	var combinesAudioAndVideo: Bool {
		get {
			configuration.sources[id: id]?.recordingOutputMode == .combinedAudioVideo
		}
		set {
			$configuration.withLock {
				$0.sources[id: id]?.recordingOutputMode = newValue ? .combinedAudioVideo : .separateFiles
			}
		}
	}

	var avDeviceFormatConfig: AVDeviceFormatConfig {
		get {
			configuration.sources[id: id]?.avDeviceFormatConfig ?? .init()
		}
		set {
			$configuration.withLock {
				$0.sources[id: id]?.avDeviceFormatConfig = newValue
			}
			if let source = configuration.sources[id: id] {
				recordingManager.update(source: source)
			}
		}
	}

	var videoDeviceID: String? {
		get {
			source?.connectionType.videoDeviceID
		}
		set {
			$configuration.withLock { configuration in
				guard var source = configuration.sources[id: id] else { return }
				source.updateAVDevices(
					videoID: newValue,
					audioID: source.connectionType.audioDeviceID,
				)
				configuration.sources[id: id] = source
			}
		}
	}

	var audioDeviceID: String? {
		get {
			source?.connectionType.audioDeviceID
		}
		set {
			$configuration.withLock { configuration in
				guard var source = configuration.sources[id: id] else { return }
				source.updateAVDevices(
					videoID: source.connectionType.videoDeviceID,
					audioID: newValue,
				)
				configuration.sources[id: id] = source
			}
		}
	}

	var videoCaptureDevice: AVCaptureDevice? {
		videoDeviceID.flatMap(AVCaptureDevice.init(uniqueID:))
	}

	var isAVDevice: Bool {
		source?.connectionType.isAVDevice ?? false
	}

	var hasVideo: Bool {
		source?.connectionType.hasVideo ?? false
	}

	var hasAudio: Bool {
		source?.connectionType.hasAudio ?? false
	}

	var canCombineAudioAndVideo: Bool {
		hasVideo && hasAudio
	}

	func canUseVideoDevice(_ device: AVCaptureDevice) -> Bool {
		!configuration.sources.contains { source in
			source.id != id && source.connectionType.videoDeviceID == device.uniqueID
		}
	}

	func canUseAudioDevice(_ device: AVCaptureDevice) -> Bool {
		!configuration.sources.contains { source in
			source.id != id && source.connectionType.audioDeviceID == device.uniqueID
		}
	}
}

struct SourceDetailView: View {
	var id: Source.ID

	var body: some View {
		_SourceDetailView(id: id)
			.id(id)
	}
}

struct _SourceDetailView: View {
	@State private var coordinator: SourceDetailCoordinator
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

	init(id: Source.ID) {
		_coordinator = .init(initialValue: .init(id: id))
	}

	var body: some View {
		ScrollView {
			Form {
				TextField("Name", text: $coordinator.customName, prompt: Text(coordinator.defaultName))

				if coordinator.hasVideo || coordinator.isAVDevice {
					Section("Video") {
						if coordinator.isAVDevice {
							Picker("Device", selection: $coordinator.videoDeviceID) {
								Text("None")
									.tag(nil as String?)
									.disabled(!coordinator.hasAudio)

								if let videoDeviceID = coordinator.videoDeviceID,
								   !availableVideoDevices.contains(where: { $0.uniqueID == videoDeviceID })
								{
									Text("Unavailable Video Device")
										.tag(videoDeviceID as String?)
								}

								ForEach(availableVideoDevices, id: \.uniqueID) { device in
									Text(device.localizedName)
										.tag(device.uniqueID as String?)
								}
							}
							.accessibilityLabel("Video Device")
						}

						if coordinator.hasVideo, coordinator.isAVDevice {
							AVDeviceFormatPicker(
								config: $coordinator.avDeviceFormatConfig,
								device: coordinator.videoCaptureDevice,
							)
						}

						if coordinator.hasVideo {
							VideoCodecPicker(codec: $coordinator.videoCodec)

							switch coordinator.videoCodec {
							case .h264:
								VideoCodecQualityPicker(quality: $coordinator.quality, losslessAvailable: false)
							case .hevc, .hevcWithAlpha:
								VideoCodecQualityPicker(quality: $coordinator.quality, losslessAvailable: true)
							default:
								EmptyView()
							}
						}
					}
				}

				if coordinator.hasAudio || coordinator.isAVDevice {
					Section("Audio") {
						if coordinator.isAVDevice {
							Picker("Device", selection: $coordinator.audioDeviceID) {
								Text("None")
									.tag(nil as String?)
									.disabled(!coordinator.hasVideo)

								if let audioDeviceID = coordinator.audioDeviceID,
								   !availableAudioDevices.contains(where: { $0.uniqueID == audioDeviceID })
								{
									Text("Unavailable Audio Device")
										.tag(audioDeviceID as String?)
								}

								ForEach(availableAudioDevices, id: \.uniqueID) { device in
									Text(device.localizedName)
										.tag(device.uniqueID as String?)
								}
							}
							.accessibilityLabel("Audio Device")
						}

						if coordinator.hasAudio {
							AudioCodecPicker(format: $coordinator.audioFormat)
						}
					}
				}

				if coordinator.canCombineAudioAndVideo {
					Section("Files") {
						Toggle("Combine audio and video", isOn: $coordinator.combinesAudioAndVideo)
					}
				}

//				Section {
//					HStack {
//						Text("Status")
//						Spacer()
//						HStack(spacing: 6) {
//							Circle()
//								.fill(isConnected ? .green : .red)
//								.frame(width: 8, height: 8)
//							Text(isConnected ? "Connected" : "Disconnected")
//								.foregroundStyle(.secondary)
//						}
//					}
//
//					HStack {
//						Text("Type")
//						Spacer()
//						Text(sourceTypeLabel)
//							.foregroundStyle(.secondary)
//					}
//
//					HStack {
//						Text("Device Name")
//						Spacer()
//						Text(source.defaultName)
//							.foregroundStyle(.secondary)
//							.lineLimit(1)
//					}
//				}
			}
		}
		.scrollClipDisabled()
	}

	private var availableVideoDevices: [AVCaptureDevice] {
		videoDiscoverySession.devices.filter(coordinator.canUseVideoDevice)
	}

	private var availableAudioDevices: [AVCaptureDevice] {
		audioDiscoverySession.devices.filter(coordinator.canUseAudioDevice)
	}

//	private var sourceTypeLabel: String {
//		switch source.connectionType {
//		case .ndi:
//			return "NDI Source"
//		case .videoDevice:
//			return "Video Device"
//		case .audioDevice:
//			return "Audio Device"
//		}
//	}
}
