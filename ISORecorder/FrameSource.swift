import AVFoundation
import CoreMedia
import NDI

enum Frame: Sendable {
	case audio(AudioFrame)
	case video(VideoFrame)
}

protocol VideoFrame: Sendable {
	var presentationTime: CMTime { get }
	var resolution: CGSize { get }
	var sampleBuffer: CMSampleBuffer? { get }
}

protocol AudioFrame: Sendable {
	var sampleBuffer: CMSampleBuffer? { get }
}

protocol FrameSource: Sendable, Identifiable {
	func frames() -> any AsyncSequence<Frame, Never>

	var name: String { get }
}

extension FrameSource {
	var sourceID: AnyHashable {
		AnyHashable(id)
	}
}

struct NDIFrameSource: FrameSource {
	var player: NDIPlayer

	func frames() -> any AsyncSequence<Frame, Never> {
		player.frames()
			.compactMap { frame in
				switch frame {
				case let .video(frame):
					return Frame.video(frame)
//				case let .audio(frame):
//					return Frame.audio(frame)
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
}

extension NDIReceivedVideoFrame: VideoFrame {
	var presentationTime: CMTime {
		presentationTime()
	}
}

extension NDIReceivedAudioFrame: AudioFrame {
	var sampleBuffer: CMSampleBuffer? {
		do {
			return try self.sampleBuffer(in: nil)
		} catch {
			log.error("Failed to create audio sample buffer from NDI frame: \(error)")
			return nil
		}
	}
}

actor AVDeviceFrameSource: FrameSource {
	var device: AVCaptureDevice

	nonisolated let name: String

	nonisolated let id: String

	let captureSession = AVCaptureSession()
	let captureAudioOutput = AVCaptureAudioDataOutput()
	let captureVideoOutput = AVCaptureVideoDataOutput()
	let delegate = SampleBufferDelegate()

	init?(deviceID: String) {
		guard let device = AVCaptureDevice(uniqueID: deviceID) else { return nil }
		self.device = device

		self.name = device.localizedName
		self.id = device.uniqueID

		do {
			let captureDeviceInput = try AVCaptureDeviceInput(device: device)
			if captureSession.canAddInput(captureDeviceInput) {
				captureSession.addInput(captureDeviceInput)
			} else {
				fatalError()
			}

			captureAudioOutput.setSampleBufferDelegate(
				delegate,
				queue: delegate.queue
			)
			captureSession.addOutput(captureAudioOutput)

			captureVideoOutput.setSampleBufferDelegate(
				delegate,
				queue: delegate.queue
			)
			captureSession.addOutput(captureVideoOutput)

			captureSession.startRunning()
		} catch {
			return nil
		}
	}

	nonisolated func frames() -> any AsyncSequence<Frame, Never> {
		let (stream, continuation) = AsyncStream.makeStream(of: Frame.self)

		delegate.add(continuation)

		return stream
	}

	final class SampleBufferDelegate: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
		let queue = DispatchQueue(label: "SampleBufferDelegate")

		private var continuations: [AsyncStream<Frame>.Continuation] = []

		func add(_ continuation: AsyncStream<Frame>.Continuation) {
			queue.async {
				self.continuations.append(continuation)
			}
		}

		func captureOutput(
			_ output: AVCaptureOutput,
			didOutput sampleBuffer: CMSampleBuffer,
			from connection: AVCaptureConnection
		) {
			for continuation in continuations {
				if output is AVCaptureAudioDataOutput {
					continuation.yield(Frame.audio(sampleBuffer))
				} else {
					continuation.yield(Frame.video(sampleBuffer))
				}
			}
		}
	}
}

extension CMSampleBuffer: VideoFrame, AudioFrame {
	var presentationTime: CMTime {
		self.presentationTimeStamp
	}

	var resolution: CGSize {
		guard let imageBuffer else { return .zero }

		let width = CVPixelBufferGetWidth(imageBuffer)
		let height = CVPixelBufferGetHeight(imageBuffer)

		return CGSize(width: width, height: height)
	}

	var sampleBuffer: CMSampleBuffer? {
		self
	}
}
