import AVFoundation
import CustomDump
import SwiftUI
import Synchronization
import Testing
@testable import ISORecorderShared

@Suite("AVSampleBufferView")
@MainActor
struct AVSampleBufferViewTests {
	@Test
	func modelRetainsOnlyLatestVideoFrame() throws {
		let model = AVSampleBufferView.Model()
		let sourceID = ConnectionID.ndi(name: "Camera")
		let firstFrame = try videoFrame(presentationTime: CMTime(value: 1, timescale: 30))
		let latestFrame = try videoFrame(presentationTime: CMTime(value: 2, timescale: 30))

		model.receive(FrameDelivery(sequence: 1, frame: .video(firstFrame)), from: sourceID)
		model.receive(FrameDelivery(
			sequence: 2,
			frame: .audio(TestAudioFrame(presentationTime: .zero)),
		), from: sourceID)
		model.receive(FrameDelivery(sequence: 3, frame: .video(latestFrame)), from: sourceID)

		expectNoDifference(model.latestFrame?.sourceID, sourceID)
		expectNoDifference(model.latestFrame?.sequence, 3)
		#expect(model.latestFrame?.frame as AnyObject === latestFrame)
	}

	@Test
	func rendererDisplaysLatestFrameOnlyOnce() throws {
		let coordinator = AVSampleBufferView.Coordinator(
			resolution: Binding<CGSize?>.constant(nil),
		)
		let renderer = TestPreviewRenderer()
		let sourceID = ConnectionID.ndi(name: "Camera")
		let olderFrame = try videoFrame(presentationTime: CMTime(value: 1, timescale: 30))
		let latestFrame = try videoFrame(presentationTime: CMTime(value: 2, timescale: 30))

		#expect(coordinator.display(
			.init(sourceID: sourceID, sequence: 2, frame: latestFrame),
			renderer: renderer,
		))
		#expect(!coordinator.display(
			.init(sourceID: sourceID, sequence: 2, frame: latestFrame),
			renderer: renderer,
		))
		#expect(!coordinator.display(
			.init(sourceID: sourceID, sequence: 1, frame: olderFrame),
			renderer: renderer,
		))

		expectNoDifference(renderer.enqueueCount, 1)
		expectNoDifference(latestFrame.sampleBufferAccessCount, 1)
		expectNoDifference(olderFrame.sampleBufferAccessCount, 0)
		expectNoDifference(coordinator.displayedFrameSequence, 2)
	}

	@Test
	func rendererDisplaysCopiedSampleBufferImmediately() throws {
		let coordinator = AVSampleBufferView.Coordinator(
			resolution: Binding<CGSize?>.constant(nil),
		)
		let renderer = TestPreviewRenderer()
		let sourceSampleBuffer = try #require(TestVideoFrame(
			presentationTime: CMTime(value: 1, timescale: 30),
			resolution: CGSize(width: 2, height: 2),
		).sampleBuffer)
		let frame = CountingVideoFrame(sampleBuffer: sourceSampleBuffer)

		#expect(coordinator.display(
			.init(sourceID: .ndi(name: "Camera"), sequence: 1, frame: frame),
			renderer: renderer,
		))

		let displayedSampleBuffer = try #require(renderer.enqueuedSampleBuffers.first)
		#expect(displayedSampleBuffer !== sourceSampleBuffer)
		#expect(displaysImmediately(displayedSampleBuffer))
		#expect(!displaysImmediately(sourceSampleBuffer))
	}

	@Test
	func rendererFlushesAndRedisplaysLatestFrameAfterDecoderFailure() throws {
		let coordinator = AVSampleBufferView.Coordinator(
			resolution: Binding<CGSize?>.constant(nil),
		)
		let renderer = TestPreviewRenderer()
		let sourceID = ConnectionID.ndi(name: "Camera")
		let frame = try videoFrame(presentationTime: CMTime(value: 1, timescale: 30))
		let latestFrame = AVSampleBufferView.LatestFrame(
			sourceID: sourceID,
			sequence: 1,
			frame: frame,
		)

		#expect(coordinator.display(latestFrame, renderer: renderer))
		renderer.requiresFlushToResumeDecoding = true
		#expect(coordinator.display(latestFrame, renderer: renderer))

		expectNoDifference(renderer.flushCount, 1)
		expectNoDifference(renderer.enqueueCount, 2)
		expectNoDifference(coordinator.displayedFrameSequence, 1)
	}

	@Test
	func dismantleReleasesLayerState() {
		let layer = AVSampleBufferDisplayLayer()
		let coordinator = AVSampleBufferView.Coordinator(
			resolution: Binding<CGSize?>.constant(nil),
		)
		coordinator.layer = layer
		coordinator.sourceID = .ndi(name: "Camera")
		coordinator.displayedFrameSequence = 42

		coordinator.dismantle(layer: layer)

		#expect(coordinator.layer == nil)
		#expect(coordinator.sourceID == nil)
		#expect(coordinator.displayedFrameSequence == nil)
	}

	private func videoFrame(presentationTime: CMTime) throws -> CountingVideoFrame {
		let sampleBuffer = try #require(TestVideoFrame(
			presentationTime: presentationTime,
			resolution: CGSize(width: 2, height: 2),
		).sampleBuffer)
		return CountingVideoFrame(sampleBuffer: sampleBuffer)
	}
}

private final class CountingVideoFrame: VideoFrame, @unchecked Sendable {
	let presentationTime = CMTime(value: 1, timescale: 30)
	let resolution = CGSize(width: 2, height: 2)
	let duration = CMTime(value: 1, timescale: 30)

	private let storedSampleBuffer: CMSampleBuffer
	private let sampleBufferAccesses = Mutex(0)

	init(sampleBuffer: CMSampleBuffer) {
		self.storedSampleBuffer = sampleBuffer
	}

	var sampleBuffer: CMSampleBuffer? {
		sampleBufferAccesses.withLock { $0 += 1 }
		return storedSampleBuffer
	}

	var sampleBufferAccessCount: Int {
		sampleBufferAccesses.withLock { $0 }
	}
}

@MainActor
private final class TestPreviewRenderer: AVSampleBufferPreviewRendering {
	var error: (any Error)?
	var requiresFlushToResumeDecoding = false

	private(set) var enqueuedSampleBuffers: [CMSampleBuffer] = []
	private(set) var flushCount = 0

	var enqueueCount: Int {
		enqueuedSampleBuffers.count
	}

	func enqueue(_ sampleBuffer: CMSampleBuffer) {
		enqueuedSampleBuffers.append(sampleBuffer)
	}

	func flush() {
		flushCount += 1
		requiresFlushToResumeDecoding = false
	}
}

private func displaysImmediately(_ sampleBuffer: CMSampleBuffer) -> Bool {
	guard let attachments = CMSampleBufferGetSampleAttachmentsArray(
		sampleBuffer,
		createIfNecessary: false,
	), CFArrayGetCount(attachments) > 0 else {
		return false
	}

	let attachment = unsafeBitCast(
		CFArrayGetValueAtIndex(attachments, 0),
		to: CFDictionary.self,
	)
	return CFDictionaryGetValue(
		attachment,
		Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
	) != nil
}
