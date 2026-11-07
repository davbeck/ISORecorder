import CoreMedia
import CoreVideo
import Dependencies
import Foundation
import Testing
@testable import ISORecorderShared
@testable import NDI

@MainActor
@Suite(.timeLimit(.minutes(1))) struct RemotePreviewTests {
	@Test func demandDoesNotDisturbRecordingSubscription() async throws {
		let source = MockFrameSource(id: .videoDevice(id: "test-camera"))
		let receivers = LockIsolated(0)
		let sends = AsyncStream<CGSize>.makeStream()
		var iterator = sends.stream.makeAsyncIterator()
		let creations = LockIsolated(0)
		var ndi = NDI()
		ndi.NDIlib_send_create = { _ in creations.withValue { $0 += 1 }; return OpaquePointer(bitPattern: 1) }
		ndi.NDIlib_send_destroy = { _ in }
		ndi.NDIlib_send_get_source_name = { _ in nil }
		ndi.NDIlib_send_get_no_connections = { _, _ in Int32(receivers.value) }
		ndi.NDIlib_send_send_video_v2 = { _, frame in
			if let frame { sends.continuation.yield(.init(width: Int(frame.pointee.xres), height: Int(frame.pointee.yres))) }
		}
		try await withDependencies {
			$0.ndi = ndi
			$0.ndiTimecode = .init(now: { .init(rawValue: 0) })
			$0.continuousClock = TestClock()
		} operation: {
			let proxy = try #require(RemotePreviewPublisher(instanceID: UUID(), sourceID: UUID(), source: source))
			#expect(source.subscriberCount == 0)
			#expect(creations.value == 1)
			await proxy.setDemand(false)
			#expect(source.subscriberCount == 0)
			let recordingFrames = await source.frames(bufferingPolicy: .recording)
			#expect(source.subscriberCount == 1)
			receivers.setValue(2)
			await proxy.setDemand(true)
			await source.waitForSubscriber(minimumCount: 2)
			source.send(.video(TestVideoFrame(presentationTime: .zero, resolution: .init(width: 1280, height: 720))))
			let size = await iterator.next(isolation: #isolation)
			#expect(size == .init(width: 640, height: 360))
			#expect(source.subscriberCount == 2)
			receivers.setValue(0)
			await proxy.setDemand(false)
			#expect(source.subscriberCount == 1)
			#expect(creations.value == 1)
			withExtendedLifetime(recordingFrames) {}
			proxy.stop()
		}
	}

	@Test func missingRuntimeLeavesSourceUnsubscribed() {
		let source = MockFrameSource()
		withDependencies { $0.ndi = nil } operation: {
			let proxy = RemotePreviewPublisher(instanceID: UUID(), sourceID: UUID(), source: source)
			#expect(proxy == nil)
			#expect(source.subscriberCount == 0)
		}
	}
}
