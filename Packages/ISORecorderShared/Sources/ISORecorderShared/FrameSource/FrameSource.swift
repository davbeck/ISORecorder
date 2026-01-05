import AVFoundation
import CoreMedia

public enum Frame: Sendable {
	case audio(AudioFrame)
	case video(VideoFrame)
}

public protocol VideoFrame: Sendable {
	var presentationTime: CMTime { get }
	var resolution: CGSize { get }
	var sampleBuffer: CMSampleBuffer? { get }
}

public protocol AudioFrame: Sendable {
	var sampleBuffer: CMSampleBuffer? { get }
}

public protocol FrameSource: Sendable, Identifiable {
	func frames() -> any AsyncSequence<Frame, Never>

	var name: String { get }

	var hasAudio: Bool { get }
	var hasVideo: Bool { get }
}

extension FrameSource {
	var sourceID: AnyHashable {
		AnyHashable(id)
	}
}
