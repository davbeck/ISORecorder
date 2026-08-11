import AVFoundation
import Foundation
import Synchronization
import Testing
@testable import ISORecorderShared

@Suite("AVDeviceFrameSource")
struct AVDeviceFrameSourceTests {
	private struct Device: Equatable {
		var id: String
		var hasAudio: Bool
		var hasVideo: Bool
	}

	@Test
	func sourceRemainsAliveWhileConfiguredDevicesAreDisconnected() {
		let source = AVDeviceFrameSource(
			source: Source(
				connectionType: .videoDevice(id: "video", audioID: "audio"),
				defaultName: "Capture Card",
			),
			notificationCenter: NotificationCenter(),
			resolveDevice: { _ in nil },
		)

		#expect(source != nil)
		#expect(source?.hasVideo == true)
		#expect(source?.hasAudio == true)
		#expect(source?.availableVideo == false)
		#expect(source?.availableAudio == false)
	}

	@Test
	func configuredPairResolvesAvailableVideoWhenAudioIsDisconnected() {
		let availableDevices = [
			"video": Device(id: "video", hasAudio: false, hasVideo: true),
		]

		let result = resolveConfiguredAVDevices(
			for: .videoDevice(id: "video", audioID: "audio"),
			resolveDevice: { availableDevices[$0] },
			supportsMediaType: { device, mediaType in
				switch mediaType {
				case .audio: device.hasAudio
				case .video: device.hasVideo
				default: false
				}
			},
		)

		#expect(result.video?.id == "video")
		#expect(result.audio == nil)
	}

	@Test
	func configuredPairResolvesAvailableAudioWhenVideoIsDisconnected() {
		let availableDevices = [
			"audio": Device(id: "audio", hasAudio: true, hasVideo: false),
		]

		let result = resolveConfiguredAVDevices(
			for: .videoDevice(id: "video", audioID: "audio"),
			resolveDevice: { availableDevices[$0] },
			supportsMediaType: { device, mediaType in
				switch mediaType {
				case .audio: device.hasAudio
				case .video: device.hasVideo
				default: false
				}
			},
		)

		#expect(result.video == nil)
		#expect(result.audio?.id == "audio")
	}

	@Test
	func boundedSubscriptionKeepsNewestFrameAndReportsEviction() async {
		let delegate = AVDeviceFrameSource.SampleBufferDelegate()
		let drops = Mutex<[FrameSourceDrop]>([])
		let stream = delegate.frames(
			bufferingPolicy: .bufferingNewest(1),
			onDrop: { drop in
				drops.withLock { $0.append(drop) }
			},
		)

		#expect(await delegate.subscriberCount() == 1)

		await delegate.yield(.video(TestVideoFrame(
			presentationTime: CMTime(value: 1, timescale: 30),
			resolution: CGSize(width: 1, height: 1),
		)))
		await delegate.yield(.video(TestVideoFrame(
			presentationTime: CMTime(value: 2, timescale: 30),
			resolution: CGSize(width: 1, height: 1),
		)))

		var iterator = stream.makeAsyncIterator()
		let receivedFrame = await iterator.next()
		guard case let .video(receivedVideoFrame) = receivedFrame else {
			Issue.record("Expected a video frame")
			return
		}

		#expect(receivedVideoFrame.presentationTime == CMTime(value: 2, timescale: 30))
		#expect(drops.withLock { $0 } == [
			FrameSourceDrop(
				media: .video,
				cause: .subscriberBuffer,
				presentationTime: CMTime(value: 1, timescale: 30),
			),
		])
	}

	@Test
	func cancelledSubscriptionIsUnregistered() async {
		let delegate = AVDeviceFrameSource.SampleBufferDelegate()
		let stream = delegate.frames(bufferingPolicy: .bufferingNewest(1), onDrop: nil)
		let consumer = Task {
			for await _ in stream {}
		}

		#expect(await delegate.subscriberCount() == 1)
		consumer.cancel()
		await consumer.value

		#expect(await delegate.subscriberCount() == 0)
	}
}
