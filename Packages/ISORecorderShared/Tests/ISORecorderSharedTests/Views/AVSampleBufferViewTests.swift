import AppKit
import AVFoundation
import CustomDump
import Foundation
import SwiftUI
import Synchronization
import Testing
@testable import ISORecorderShared

@Suite("AVSampleBufferView", .timeLimit(.minutes(1)))
@MainActor
struct AVSampleBufferViewTests {
	@Test
	func previewUpdatesResolutionOutsideLayerRendering() async throws {
		let source = MockFrameSource(hasAudio: false)
		var updates: [(size: CGSize?, duringRendering: Bool)] = []
		let (renderedFrames, renderedContinuation) = AsyncStream<Int>.makeStream()
		var rendered = renderedFrames.makeAsyncIterator()
		let view = NSHostingView(rootView: PreviewResolutionTestView(source: source) { size in
			updates.append((size, Thread.callStackSymbols.contains { $0.contains("updateCALayer") || $0.contains("updateNSView") || $0.contains("updateLayer") }))
		})
		let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 240), styleMask: [.titled], backing: .buffered, defer: false)
		window.isReleasedWhenClosed = false
		window.contentView = view
		window.orderFront(nil)
		defer { window.close(); renderedContinuation.finish() }
		await source.waitForSubscriber()

		let sizes = [CGSize(width: 320, height: 180), CGSize(width: 320, height: 180), CGSize(width: 160, height: 120)]
		for (index, size) in sizes.enumerated() {
			let sample = try #require(TestVideoFrame(presentationTime: CMTime(value: Int64(index), timescale: 30), resolution: size).sampleBuffer)
			let frame = CountingVideoFrame(sampleBuffer: sample, resolution: size) { renderedContinuation.yield(index) }
			source.send(.video(frame))
			let displayed = await rendered.next()
			#expect(displayed == index)
		}

		expectNoDifference(updates.map(\.size), [sizes[0], sizes[2]])
		#expect(updates.allSatisfy { !$0.duringRendering })
	}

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
		let coordinator = AVSampleBufferView.Coordinator()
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
		let coordinator = AVSampleBufferView.Coordinator()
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
		let coordinator = AVSampleBufferView.Coordinator()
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
		let coordinator = AVSampleBufferView.Coordinator()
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
	let resolution: CGSize
	let duration = CMTime(value: 1, timescale: 30)

	private let storedSampleBuffer: CMSampleBuffer
	private let sampleBufferAccesses = Mutex(0)
	private let onSampleBuffer: @Sendable () -> Void

	init(sampleBuffer: CMSampleBuffer, resolution: CGSize = CGSize(width: 2, height: 2), onSampleBuffer: @escaping @Sendable () -> Void = {}) {
		self.storedSampleBuffer = sampleBuffer
		self.resolution = resolution
		self.onSampleBuffer = onSampleBuffer
	}

	var sampleBuffer: CMSampleBuffer? {
		sampleBufferAccesses.withLock { $0 += 1 }
		onSampleBuffer()
		return storedSampleBuffer
	}

	var sampleBufferAccessCount: Int {
		sampleBufferAccesses.withLock { $0 }
	}
}

private struct PreviewResolutionTestView: View {
	var source: MockFrameSource
	var onResolution: (CGSize?) -> Void
	@State private var resolution: CGSize?

	var body: some View {
		AVSampleBufferView(frameSource: source, resolution: Binding(get: { resolution }, set: {
			onResolution($0)
			resolution = $0
		}))
		.aspectRatio(resolution ?? CGSize(width: 16, height: 9), contentMode: .fit)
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
