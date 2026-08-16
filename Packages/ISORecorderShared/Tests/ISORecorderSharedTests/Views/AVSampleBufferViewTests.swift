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
	func rendererBackpressureDiscardsPreviewFramesUntilReady() throws {
		let coordinator = AVSampleBufferView.Coordinator(
			resolution: Binding<CGSize?>.constant(nil),
		)
		let renderer = TestPreviewRenderer(isReadyForMoreMediaData: false)
		let sampleBuffer = try #require(TestVideoFrame(
			presentationTime: CMTime(value: 1, timescale: 30),
			resolution: CGSize(width: 2, height: 2),
		).sampleBuffer)
		let frame = CountingVideoFrame(sampleBuffer: sampleBuffer)

		#expect(!coordinator.display(
			frame,
			renderer: renderer,
		))
		expectNoDifference(renderer.enqueueCount, 0)
		expectNoDifference(frame.sampleBufferAccessCount, 0)

		renderer.isReadyForMoreMediaData = true

		#expect(coordinator.display(
			frame,
			renderer: renderer,
		))
		expectNoDifference(renderer.enqueueCount, 1)
		expectNoDifference(frame.sampleBufferAccessCount, 1)
	}

	@Test
	func rendererFlushesBeforeResumingPreview() throws {
		let coordinator = AVSampleBufferView.Coordinator(
			resolution: Binding<CGSize?>.constant(nil),
		)
		coordinator.isTimebaseSynchronized = true
		let renderer = TestPreviewRenderer(
			isReadyForMoreMediaData: false,
			requiresFlushToResumeDecoding: true,
			becomesReadyAfterFlush: true,
		)
		let sampleBuffer = try #require(TestVideoFrame(
			presentationTime: CMTime(value: 1, timescale: 30),
			resolution: CGSize(width: 2, height: 2),
		).sampleBuffer)
		let frame = CountingVideoFrame(sampleBuffer: sampleBuffer)

		#expect(coordinator.display(
			frame,
			renderer: renderer,
		))
		expectNoDifference(renderer.flushCount, 1)
		expectNoDifference(renderer.enqueueCount, 1)
		#expect(!coordinator.isTimebaseSynchronized)
	}

	@Test
	func dismantleCancelsSubscriptionAndReleasesLayer() async throws {
		let source = MockFrameSource(hasAudio: false, hasVideo: true)
		let layer = AVSampleBufferDisplayLayer()
		var coordinator: AVSampleBufferView.Coordinator? = AVSampleBufferView.Coordinator(
			resolution: Binding<CGSize?>.constant(nil),
		)
		weak let weakCoordinator = coordinator

		coordinator?.update(
			layer: layer,
			frameSource: source,
			resolution: Binding<CGSize?>.constant(nil),
		)
		await source.waitForSubscriber()

		let framesTask = try #require(coordinator?.framesTask)
		#expect(layer.controlTimebase != nil)

		try AVSampleBufferView.dismantleCALayer(
			layer,
			coordinator: #require(coordinator),
		)

		#expect(framesTask.isCancelled)
		#expect(coordinator?.framesTask == nil)
		#expect(coordinator?.frameSource == nil)
		#expect(coordinator?.layer == nil)
		#expect(layer.controlTimebase == nil)

		coordinator = nil
		await framesTask.value
		#expect(weakCoordinator == nil)
		source.finish()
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
	var isReadyForMoreMediaData: Bool
	var requiresFlushToResumeDecoding: Bool

	let becomesReadyAfterFlush: Bool
	private(set) var enqueueCount = 0
	private(set) var flushCount = 0

	init(
		isReadyForMoreMediaData: Bool,
		requiresFlushToResumeDecoding: Bool = false,
		becomesReadyAfterFlush: Bool = false,
	) {
		self.isReadyForMoreMediaData = isReadyForMoreMediaData
		self.requiresFlushToResumeDecoding = requiresFlushToResumeDecoding
		self.becomesReadyAfterFlush = becomesReadyAfterFlush
	}

	func enqueue(_ sampleBuffer: CMSampleBuffer) {
		enqueueCount += 1
	}

	func flush() {
		flushCount += 1
		requiresFlushToResumeDecoding = false
		if becomesReadyAfterFlush {
			isReadyForMoreMediaData = true
		}
	}
}
