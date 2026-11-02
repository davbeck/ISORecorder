import CoreMedia
import Synchronization

/// Keeps audio and video on one source clock even when its epoch is camera uptime.
final class FrameSourceClock: Sendable {
	private struct Anchor: Sendable {
		var sourceTime: CMTime
		var hostTime: CMTime
	}

	private struct State: Sendable {
		var anchor: Anchor?
		var audioTime: CMTime?
		var videoTime: CMTime?
	}

	private let state = Mutex(State())

	func observe(_ time: CMTime, media: FrameSourceDrop.Media, at hostTime: CMTime) {
		state.withLock { state in
			let previous: CMTime?
			switch media {
			case .audio: previous = state.audioTime
			case .video: previous = state.videoTime
			case .boundary: return
			}
			if state.anchor == nil || previous.map({ $0 - time >= CMTime(seconds: 1, preferredTimescale: 600) }) == true {
				state = State(anchor: Anchor(sourceTime: time, hostTime: hostTime))
			}
			switch media {
			case .audio: state.audioTime = time
			case .video: state.videoTime = time
			case .boundary: break
			}
		}
	}

	func presentationTime(forHostTime time: CMTime) -> CMTime? {
		state.withLock { state in
			guard let anchor = state.anchor else { return nil }
			return anchor.sourceTime + (time - anchor.hostTime)
		}
	}
}
