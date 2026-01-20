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
	var sampleRate: Int { get }
	var numberOfChannels: Int { get }
	var sampleBuffer: CMSampleBuffer? { get }
}

public protocol FrameSource: Sendable, Identifiable {
	var id: ConnectionID { get }

	var hasAudio: Bool { get }

	var hasVideo: Bool { get }

	func frames() -> any AsyncSequence<Frame, Never>
}
