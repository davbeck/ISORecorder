import AVFoundation
import CoreMedia
import Dependencies
import NDI

public enum Frame: Sendable {
	case audio(AudioFrame)
	case video(VideoFrame)
}

enum FrameBufferingPolicy: Equatable, Sendable {
	/// Keeps the most recently received frames up to the supplied limit.
	///
	/// AVCapture delegates must return promptly, so a bounded queue protects the
	/// capture session when an encoder temporarily falls behind. Recording uses a
	/// deliberately deep queue while previews and meters can request a shallower
	/// low-latency queue.
	case bufferingNewest(Int)

	static let recording: Self = .bufferingNewest(240)
	static let lowLatency: Self = .bufferingNewest(1)

	var asyncStreamPolicy: AsyncStream<Frame>.Continuation.BufferingPolicy {
		switch self {
		case let .bufferingNewest(limit):
			precondition(limit > 0, "A frame buffer must hold at least one frame")
			return .bufferingNewest(limit)
		}
	}
}

struct FrameSourceDrop: Equatable, Sendable {
	enum Media: Equatable, Sendable {
		case audio
		case video
	}

	enum Cause: Equatable, Sendable {
		/// The capture system could not deliver a frame to the application.
		case capture
		/// A subscriber did not consume frames before its bounded buffer filled.
		case subscriberBuffer
		/// A received source frame could not be converted into a sample buffer.
		case conversion
	}

	var media: Media
	var cause: Cause
	var presentationTime: CMTime?
}

typealias FrameSourceDropHandler = @Sendable (FrameSourceDrop) -> Void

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

/// A source that can tailor buffering and report drops for each subscriber.
///
/// This refines `FrameSource` without making existing source implementations
/// adopt the API atomically. Callers should use the `FrameSource` extension
/// below, which falls back to the source's existing stream when necessary.
protocol BufferedFrameSource: FrameSource {
	func frames(
		bufferingPolicy: FrameBufferingPolicy,
		onDrop: FrameSourceDropHandler?,
	) -> any AsyncSequence<Frame, Never>
}

public extension FrameSource {
	func update(formatConfig: AVDeviceFormatConfig) async {}
}

extension FrameSource {
	func frames(
		bufferingPolicy: FrameBufferingPolicy,
		onDrop: FrameSourceDropHandler? = nil,
	) -> any AsyncSequence<Frame, Never> {
		guard let source = self as? any BufferedFrameSource else {
			return frames()
		}

		return source.frames(bufferingPolicy: bufferingPolicy, onDrop: onDrop)
	}
}

extension Frame {
	var sourceDropMedia: FrameSourceDrop.Media {
		switch self {
		case .audio:
			return .audio
		case .video:
			return .video
		}
	}

	var presentationTime: CMTime? {
		switch self {
		case .audio:
			// Avoid forcing a potentially expensive audio conversion merely to
			// report an already-evicted frame.
			return nil
		case let .video(frame):
			return frame.presentationTime
		}
	}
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
