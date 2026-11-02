import AVFoundation
import CoreMedia
import Dependencies
import NDI
import Synchronization

public enum Frame: Sendable {
	case audio(AudioFrame)
	case video(VideoFrame)
	case boundary(UUID)
}

public struct FrameDelivery: Sendable {
	public let sequence: UInt64
	public let frame: Frame

	public init(sequence: UInt64, frame: Frame) {
		self.sequence = sequence
		self.frame = frame
	}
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

	var asyncStreamPolicy: AsyncStream<FrameDelivery>.Continuation.BufferingPolicy {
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
		case boundary(UUID)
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
	/// The sequence of the incoming delivery that evicted this frame from a
	/// subscriber buffer. Non-buffer drops do not have a replacement delivery.
	var replacementSequence: UInt64?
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

	func frames() async -> any AsyncSequence<FrameDelivery, Never>

	func update(formatConfig: AVDeviceFormatConfig) async

	func enqueueBoundary(id: UUID) async -> Bool

	/// Waits until source-side delivery bookkeeping for previously yielded frames
	/// (including buffer-drop callbacks) has completed.
	func synchronizeFrameDelivery() async

	/// Maps a Mac host-clock instant into this source's media clock, when known.
	func presentationTime(forHostTime time: CMTime) -> CMTime?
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
	) async -> any AsyncSequence<FrameDelivery, Never>
}

public extension FrameSource {
	func update(formatConfig: AVDeviceFormatConfig) async {}

	func enqueueBoundary(id: UUID) async -> Bool { false }

	func synchronizeFrameDelivery() async {}

	func presentationTime(forHostTime time: CMTime) -> CMTime? { nil }
}

extension FrameSource {
	func frames(
		bufferingPolicy: FrameBufferingPolicy,
		onDrop: FrameSourceDropHandler? = nil,
	) async -> any AsyncSequence<FrameDelivery, Never> {
		guard let source = self as? any BufferedFrameSource else {
			return await frames()
		}

		return await source.frames(bufferingPolicy: bufferingPolicy, onDrop: onDrop)
	}
}

/// A single subscriber's bounded, sequenced delivery buffer.
///
/// Keeping sequence assignment and eviction reporting together ensures that a
/// dropped boundary can identify the exact delivery that replaced it.
final class FrameDeliveryBuffer: @unchecked Sendable {
	private struct State: Sendable {
		var continuation: AsyncStream<FrameDelivery>.Continuation
		var nextSequence: UInt64 = 1
		var onDrop: FrameSourceDropHandler?
	}

	let stream: AsyncStream<FrameDelivery>
	private let state: Mutex<State>

	init(
		bufferingPolicy: FrameBufferingPolicy,
		onDrop: FrameSourceDropHandler?,
		onTermination: @escaping @Sendable (AsyncStream<FrameDelivery>.Continuation.Termination) -> Void,
	) {
		let (stream, continuation) = AsyncStream.makeStream(
			of: FrameDelivery.self,
			bufferingPolicy: bufferingPolicy.asyncStreamPolicy,
		)
		self.stream = stream
		self.state = Mutex(State(continuation: continuation, onDrop: onDrop))
		continuation.onTermination = onTermination
	}

	/// Returns whether the stream still had a subscriber for this delivery.
	///
	/// Upstream evictions are sequenced with the incoming delivery under the same
	/// lock. A local eviction is reported first because it predates any upstream
	/// frame that the incoming delivery replaced.
	@discardableResult
	func yield(
		_ frame: Frame,
		upstreamDrops: [FrameSourceDrop] = [],
	) -> Bool {
		state.withLock { state in
			let delivery = FrameDelivery(sequence: state.nextSequence, frame: frame)
			state.nextSequence += 1

			let wasDelivered: Bool
			switch state.continuation.yield(delivery) {
			case .enqueued:
				wasDelivered = true
			case let .dropped(droppedDelivery):
				state.onDrop?(FrameSourceDrop(
					media: droppedDelivery.frame.sourceDropMedia,
					cause: .subscriberBuffer,
					presentationTime: droppedDelivery.frame.presentationTime,
					replacementSequence: delivery.sequence,
				))
				wasDelivered = true
			case .terminated:
				wasDelivered = false
			@unknown default:
				wasDelivered = false
			}

			if wasDelivered {
				for var drop in upstreamDrops {
					drop.replacementSequence = delivery.sequence
					state.onDrop?(drop)
				}
			}
			return wasDelivered
		}
	}

	func finish() {
		state.withLock {
			$0.continuation.finish()
		}
	}

	func report(_ drop: FrameSourceDrop) {
		state.withLock {
			$0.onDrop?(drop)
		}
	}

	/// Waits for an in-progress yield and its synchronous drop callback.
	func synchronizeDelivery() {
		state.withLock { _ in }
	}
}

extension Frame {
	var sourceDropMedia: FrameSourceDrop.Media {
		switch self {
		case .audio:
			return .audio
		case .video:
			return .video
		case let .boundary(id):
			return .boundary(id)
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
		case .boundary:
			return nil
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
