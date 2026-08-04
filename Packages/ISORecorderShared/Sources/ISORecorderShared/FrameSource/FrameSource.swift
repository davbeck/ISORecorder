import AVFoundation
import CoreMedia
import Dependencies
import NDI

public enum Frame: Sendable {
	case audio(AudioFrame)
	case video(VideoFrame)
}

public protocol VideoFrame: Sendable {
	var presentationTime: CMTime { get }
	var duration: CMTime { get }
	var resolution: CGSize { get }
	var sampleBuffer: CMSampleBuffer? { get }
}

public protocol AudioFrame: Sendable {
	var sampleRate: Int { get }
	var numberOfChannels: Int { get }
	var sampleBuffer: CMSampleBuffer? { get }
}

public protocol FrameSource: Sendable, Identifiable {
	var id: ConnectionID { get }

	var hasAudio: Bool { get }

	var hasVideo: Bool { get }

	func frames() -> any AsyncSequence<Frame, Never>

	func update(formatConfig: AVDeviceFormatConfig) async
}

public extension FrameSource {
	func update(formatConfig: AVDeviceFormatConfig) async {}
}

struct FrameSourceFactory: Sendable {
	var createFrameSource: @Sendable (_ source: Source) -> (any FrameSource)?

	init(
		createFrameSource: @escaping @Sendable (_ source: Source) -> (any FrameSource)? = unimplemented("createFrameSource", placeholder: nil))
	{
		self.createFrameSource = createFrameSource
	}

	func create(for source: Source) -> (any FrameSource)? {
		createFrameSource(source)
	}
}

extension FrameSourceFactory: DependencyKey {
	static let liveValue: FrameSourceFactory = .init { source in
		switch source.connectionType {
		case let .ndi(name):
			return NDIFrameSource(
				player: NDIPlayer.player(for: name),
			)
		case .videoDevice, .audioDevice:
			return AVDeviceFrameSource(
				source: source,
			)
		}
	}

	static var testValue: FrameSourceFactory {
		self.init()
	}

	static var previewValue: FrameSourceFactory {
		self.init { source in
			MockFrameSource(id: source.connectionType)
		}
	}
}

extension DependencyValues {
	var frameSource: FrameSourceFactory {
		get { self[FrameSourceFactory.self] }
		set { self[FrameSourceFactory.self] = newValue }
	}
}
