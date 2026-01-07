import CoreMedia
import NDI

struct NDIFrameSource: FrameSource {
	@Feature(.ndiAudio) var ndiAudioEnabled

	var player: NDIPlayer

	func frames() -> any AsyncSequence<Frame, Never> {
		player.frames()
			.compactMap { frame in
				switch frame {
				case let .video(frame):
					return Frame.video(frame)
				case let .audio(frame):
					if ndiAudioEnabled {
						return Frame.audio(frame)
					} else {
						return nil
					}
				default:
					return nil
				}
			}
	}

	var name: String {
		player.sourceName
	}

	var id: String {
		player.sourceName
	}

	var hasAudio: Bool {
		ndiAudioEnabled
	}

	var hasVideo: Bool {
		true
	}
}

extension NDIReceivedVideoFrame: VideoFrame {
	public var presentationTime: CMTime {
		presentationTime()
	}
}

extension NDIReceivedAudioFrame: AudioFrame {
	public var sampleBuffer: CMSampleBuffer? {
		do {
			return try self.sampleBuffer(in: nil)
		} catch {
			log.error("Failed to create audio sample buffer from NDI frame: \(error)")
			return nil
		}
	}
}
