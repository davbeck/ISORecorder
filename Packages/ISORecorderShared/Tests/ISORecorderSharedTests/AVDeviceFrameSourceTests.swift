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

	private struct ScheduledRecovery: Sendable {
		var queue: DispatchQueue
		var delay: Duration
		var operation: @Sendable () -> Void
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
	func rebuildDispositionRetriesEnumeratedFailures() {
		#expect(captureSessionRebuildDisposition(
			resolvedAudio: false,
			configuredAudio: false,
			resolvedVideo: false,
			configuredVideo: false,
			isRunning: false,
		) == .waitingForDevice)
		#expect(captureSessionRebuildDisposition(
			resolvedAudio: false,
			configuredAudio: false,
			resolvedVideo: true,
			configuredVideo: true,
			isRunning: true,
		) == .healthy)
		#expect(captureSessionRebuildDisposition(
			resolvedAudio: true,
			configuredAudio: false,
			resolvedVideo: true,
			configuredVideo: true,
			isRunning: true,
		) == .retry)
		#expect(captureSessionRebuildDisposition(
			resolvedAudio: false,
			configuredAudio: false,
			resolvedVideo: true,
			configuredVideo: true,
			isRunning: false,
		) == .retry)
	}

	@Test
	func runtimeErrorAndInterruptionEndRecoverStoppedSession() async {
		let notificationCenter = NotificationCenter()
		let captureSession = AVCaptureSession()
		let rebuildCount = Mutex(0)
		guard let source = AVDeviceFrameSource(
			source: Source(
				connectionType: .videoDevice(id: "video"),
				defaultName: "Capture Card",
			),
			notificationCenter: notificationCenter,
			resolveDevice: { _ in nil },
			captureSession: captureSession,
			recoveryScheduler: { _, _, operation in operation() },
			rebuildDispositionOverride: {
				rebuildCount.withLock { $0 += 1 }
				return .healthy
			},
		) else {
			Issue.record("Expected an AV device frame source")
			return
		}

		await source.waitUntilIdle()
		#expect(rebuildCount.withLock { $0 } == 1)

		notificationCenter.post(
			name: AVCaptureSession.runtimeErrorNotification,
			object: captureSession,
		)
		await source.waitUntilIdle()
		#expect(rebuildCount.withLock { $0 } == 2)

		notificationCenter.post(
			name: AVCaptureSession.interruptionEndedNotification,
			object: captureSession,
		)
		await source.waitUntilIdle()
		#expect(rebuildCount.withLock { $0 } == 3)
	}

	@Test
	func transientRecoveryRetriesUseCappedBackoff() async throws {
		let scheduledRecoveries = Mutex<[ScheduledRecovery]>([])
		let rebuildCount = Mutex(0)
		guard let source = AVDeviceFrameSource(
			source: Source(
				connectionType: .videoDevice(id: "video"),
				defaultName: "Capture Card",
			),
			notificationCenter: NotificationCenter(),
			resolveDevice: { _ in nil },
			recoveryScheduler: { queue, delay, operation in
				scheduledRecoveries.withLock {
					$0.append(ScheduledRecovery(
						queue: queue,
						delay: delay,
						operation: operation,
					))
				}
			},
			rebuildDispositionOverride: {
				let attempt = rebuildCount.withLock { count -> Int in
					count += 1
					return count
				}
				return attempt < AVDeviceFrameSource.recoveryRetryDelays.count + 3 ? .retry : .healthy
			},
		) else {
			Issue.record("Expected an AV device frame source")
			return
		}

		await source.waitUntilIdle()
		var observedDelays: [Duration] = []
		for _ in 0 ..< AVDeviceFrameSource.recoveryRetryDelays.count + 2 {
			let nextRecovery: ScheduledRecovery? = scheduledRecoveries.withLock { recoveries in
				guard !recoveries.isEmpty else { return nil }
				return recoveries.removeFirst()
			}
			let recovery = try #require(nextRecovery)
			observedDelays.append(recovery.delay)
			recovery.queue.async(execute: recovery.operation)
			await source.waitUntilIdle()
		}

		#expect(observedDelays == AVDeviceFrameSource.recoveryRetryDelays + [.seconds(4), .seconds(4)])
		#expect(scheduledRecoveries.withLock { $0.isEmpty })
		#expect(rebuildCount.withLock { $0 } == observedDelays.count + 1)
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
		let receivedDelivery = await iterator.next()
		guard case let .video(receivedVideoFrame) = receivedDelivery?.frame else {
			Issue.record("Expected a video frame")
			return
		}

		#expect(receivedDelivery?.sequence == 2)
		#expect(receivedVideoFrame.presentationTime == CMTime(value: 2, timescale: 30))
		#expect(drops.withLock { $0 } == [
			FrameSourceDrop(
				media: .video,
				cause: .subscriberBuffer,
				presentationTime: CMTime(value: 1, timescale: 30),
				replacementSequence: 2,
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

	@Test
	func boundaryDeliverySucceedsOnlyForLiveSubscriptions() async {
		let delegate = AVDeviceFrameSource.SampleBufferDelegate()
		let stream = delegate.frames(bufferingPolicy: .bufferingNewest(1), onDrop: nil)
		#expect(await delegate.subscriberCount() == 1)

		let id = UUID()
		#expect(await delegate.yieldIfSubscribed(.boundary(id)))
		var iterator = stream.makeAsyncIterator()
		let delivery = await iterator.next()
		guard case let .boundary(receivedID) = delivery?.frame else {
			Issue.record("Expected a boundary")
			return
		}
		#expect(delivery?.sequence == 1)
		#expect(receivedID == id)

		let consumer = Task {
			for await _ in stream {}
		}
		consumer.cancel()
		await consumer.value
		#expect(await delegate.subscriberCount() == 0)
		#expect(await !(delegate.yieldIfSubscribed(.boundary(UUID()))))
	}

	@Test
	func droppedBoundaryIdentifiesItsReplacementDelivery() async {
		let delegate = AVDeviceFrameSource.SampleBufferDelegate()
		let drops = Mutex<[FrameSourceDrop]>([])
		let stream = delegate.frames(
			bufferingPolicy: .bufferingNewest(1),
			onDrop: { drop in
				drops.withLock { $0.append(drop) }
			},
		)
		#expect(await delegate.subscriberCount() == 1)

		let boundaryID = UUID()
		await delegate.yield(.boundary(boundaryID))
		await delegate.yield(.video(TestVideoFrame(
			presentationTime: CMTime(value: 2, timescale: 30),
			resolution: CGSize(width: 1, height: 1),
		)))

		var iterator = stream.makeAsyncIterator()
		let delivery = await iterator.next()
		guard case .video = delivery?.frame else {
			Issue.record("Expected the replacement video frame")
			return
		}
		#expect(delivery?.sequence == 2)
		#expect(drops.withLock { $0 } == [
			FrameSourceDrop(
				media: .boundary(boundaryID),
				cause: .subscriberBuffer,
				presentationTime: nil,
				replacementSequence: 2,
			),
		])
	}
}
