import CoreMedia
import NDI

struct NDIFrameSource: BufferedFrameSource {
	@Feature(.ndiAudio) var ndiAudioEnabled

	let id: ConnectionID
	let player: NDIPlayer

	init(player: NDIPlayer) {
		self.id = .ndi(name: player.sourceName)
		self.player = player
	}

	func frames() -> any AsyncSequence<Frame, Never> {
		frames(bufferingPolicy: .recording, onDrop: nil)
	}

	func frames(
		bufferingPolicy: FrameBufferingPolicy,
		onDrop: FrameSourceDropHandler?,
	) -> any AsyncSequence<Frame, Never> {
		let isAudioEnabled = ndiAudioEnabled
		return player.frames(
			bufferingPolicy: bufferingPolicy.ndiPolicy,
			onDroppedFrame: { frame in
				guard let drop = frame.sourceDrop(isAudioEnabled: isAudioEnabled) else { return }
				onDrop?(drop)
			},
		)
		.compactMap { frame in
			switch frame {
			case let .video(frame):
				return Frame.video(frame)
			case let .audio(frame):
				if isAudioEnabled {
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

private extension FrameBufferingPolicy {
	var ndiPolicy: NDIFrameBufferingPolicy {
		switch self {
		case let .bufferingNewest(limit):
			.bufferingNewest(limit)
		}
	}
}

private extension NDIReceivedFrame {
	func sourceDrop(isAudioEnabled: Bool) -> FrameSourceDrop? {
		switch self {
		case let .video(frame):
			FrameSourceDrop(
				media: .video,
				cause: .subscriberBuffer,
				presentationTime: frame.presentationTime,
			)
		case .audio where isAudioEnabled:
			FrameSourceDrop(
				media: .audio,
				cause: .subscriberBuffer,
				presentationTime: nil,
			)
		default:
			nil
		}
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
