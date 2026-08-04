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

	/// Returns the AVCaptureDevice for video/audio device sources, nil for NDI
	var captureDevice: AVCaptureDevice? {
		guard let source = configuration.sources[id: id] else { return nil }
		switch source.connectionType {
		case .ndi:
			return nil
		case let .videoDevice(id), let .audioDevice(id):
			return AVCaptureDevice(uniqueID: id)
		}
	}

	/// Returns true if this source is a video device (not NDI or audio-only)
	var isVideoDevice: Bool {
		guard let source = configuration.sources[id: id] else { return false }
		if case .videoDevice = source.connectionType {
			return true
		}
		return false
	}

	var canCombineAudioAndVideo: Bool {
		guard let source = configuration.sources[id: id] else { return false }
		if case .ndi = source.connectionType {
			return true
		}
		return false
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

	init(id: Source.ID) {
		_coordinator = .init(initialValue: .init(id: id))
	}

	var body: some View {
		ScrollView {
			Form {
				TextField("Name", text: $coordinator.customName, prompt: Text(coordinator.defaultName))

				if coordinator.isVideoDevice {
					Section("Capture") {
						AVDeviceFormatPicker(
							config: $coordinator.avDeviceFormatConfig,
							device: coordinator.captureDevice,
						)
					}
				}

				Section("Video") {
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

				Section("Audio") {
					AudioCodecPicker(format: $coordinator.audioFormat)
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
