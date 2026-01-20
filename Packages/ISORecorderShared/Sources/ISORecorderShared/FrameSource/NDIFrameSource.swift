import CoreMedia
import NDI

struct NDIFrameSource: FrameSource {
	@Feature(.ndiAudio) var ndiAudioEnabled
	
	let id: ConnectionID
	let player: NDIPlayer

	init(player: NDIPlayer) {
		self.id = .ndi(name: player.sourceName)
		self.player = player
	}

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

	var sourceName: String {
		player.sourceName
	}

	var connectionType: ConnectionID {
		.ndi(name: player.sourceName)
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
			return try self.sampleBuffer(in: nil, interleaved: true)
		} catch {
			log.error("Failed to create audio sample buffer from NDI frame: \(error)")
			return nil
		}
	}
}
