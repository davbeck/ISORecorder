import AVFoundation
import CoreMedia
import Observation
import SwiftUI

@MainActor
protocol AVSampleBufferPreviewRendering: AnyObject {
	var error: (any Error)? { get }
	var requiresFlushToResumeDecoding: Bool { get }

	func enqueue(_ sampleBuffer: CMSampleBuffer)
	func flush()
}

extension AVSampleBufferVideoRenderer: AVSampleBufferPreviewRendering {}

struct AVSampleBufferView: View {
	var frameSource: any FrameSource
	@Binding var resolution: CGSize?

	var videoGravity: AVLayerVideoGravity = .resizeAspect

	@State private var model = Model()

	var body: some View {
		AVSampleBufferLayer(
			sourceID: frameSource.id,
			latestFrame: model.latestFrame,
			videoGravity: videoGravity,
		)
		.task(id: frameSource.id) {
			await receiveFrames()
		}
	}

	private func receiveFrames() async {
		let sourceID = frameSource.id
		model.reset()

		let frames = await frameSource.frames(bufferingPolicy: .lowLatency)
		for await delivery in frames {
			guard !Task.isCancelled else { return }
			if case let .video(frame) = delivery.frame, resolution != frame.resolution {
				resolution = frame.resolution
			}
			model.receive(delivery, from: sourceID)
		}
	}

	struct LatestFrame {
		var sourceID: ConnectionID
		var sequence: UInt64
		var frame: any VideoFrame
	}

	@MainActor
	@Observable
	final class Model {
		var latestFrame: LatestFrame?

		func receive(_ delivery: FrameDelivery, from sourceID: ConnectionID) {
			guard case let .video(frame) = delivery.frame else { return }
			latestFrame = LatestFrame(
				sourceID: sourceID,
				sequence: delivery.sequence,
				frame: frame,
			)
		}

		func reset() {
			latestFrame = nil
		}
	}

	@MainActor
	final class Coordinator {
		var layer: AVSampleBufferDisplayLayer?
		var sourceID: ConnectionID?
		var displayedFrameSequence: UInt64?

		func update(
			layer: AVSampleBufferDisplayLayer,
			sourceID: ConnectionID,
			latestFrame: LatestFrame?,
		) {
			if layer !== self.layer || sourceID != self.sourceID {
				if let previousLayer = self.layer, previousLayer !== layer {
					self.reset(layer: previousLayer)
				}

				self.layer = layer
				self.sourceID = sourceID
				self.displayedFrameSequence = nil
				layer.sampleBufferRenderer.flush(removingDisplayedImage: true)

				if let error = layer.sampleBufferRenderer.error {
					log.error("AVSampleBufferDisplayLayer error", error)
				}
			}

			guard let latestFrame, latestFrame.sourceID == sourceID else { return }
			self.display(latestFrame, renderer: layer.sampleBufferRenderer)
		}

		@discardableResult
		func display(
			_ latestFrame: LatestFrame,
			renderer: any AVSampleBufferPreviewRendering,
		) -> Bool {
			if renderer.requiresFlushToResumeDecoding {
				renderer.flush()
				self.displayedFrameSequence = nil
			}

			if let displayedFrameSequence,
			   latestFrame.sequence <= displayedFrameSequence
			{
				return false
			}

			guard let sourceSampleBuffer = latestFrame.frame.sampleBuffer,
			      let displaySampleBuffer = makeImmediateDisplayCopy(of: sourceSampleBuffer)
			else {
				return false
			}

			renderer.enqueue(displaySampleBuffer)
			self.displayedFrameSequence = latestFrame.sequence

			if let error = renderer.error {
				log.error("AVSampleBufferDisplayLayer enqueue error", error)
			}

			return true
		}

		func dismantle(layer: AVSampleBufferDisplayLayer) {
			self.reset(layer: layer)
			self.layer = nil
			self.sourceID = nil
			self.displayedFrameSequence = nil
		}

		private func reset(layer: AVSampleBufferDisplayLayer) {
			layer.sampleBufferRenderer.flush(removingDisplayedImage: true)
		}
	}
}

private struct AVSampleBufferLayer: CALayerRepresentable {
	var sourceID: ConnectionID
	var latestFrame: AVSampleBufferView.LatestFrame?
	var videoGravity: AVLayerVideoGravity

	func makeCALayer(context: Context) -> AVSampleBufferDisplayLayer {
		AVSampleBufferDisplayLayer()
	}

	func updateCALayer(_ layer: CALayerType, context: Context) {
		layer.videoGravity = videoGravity
		context.coordinator.update(
			layer: layer,
			sourceID: sourceID,
			latestFrame: latestFrame,
		)
	}

	static func dismantleCALayer(_ layer: CALayerType, coordinator: Coordinator) {
		coordinator.dismantle(layer: layer)
	}

	func makeCoordinator() -> AVSampleBufferView.Coordinator {
		AVSampleBufferView.Coordinator()
	}
}

private func makeImmediateDisplayCopy(of source: CMSampleBuffer) -> CMSampleBuffer? {
	var copy: CMSampleBuffer?
	let status = CMSampleBufferCreateCopy(
		allocator: kCFAllocatorDefault,
		sampleBuffer: source,
		sampleBufferOut: &copy,
	)
	guard status == noErr, let copy else {
		log.error("Failed to copy video sample buffer for preview with status: \(status)")
		return nil
	}

	guard let attachments = CMSampleBufferGetSampleAttachmentsArray(
		copy,
		createIfNecessary: true,
	), CFArrayGetCount(attachments) > 0 else {
		log.error("Failed to create video sample attachments for preview")
		return nil
	}

	let attachment = unsafeBitCast(
		CFArrayGetValueAtIndex(attachments, 0),
		to: CFMutableDictionary.self,
	)
	CFDictionarySetValue(
		attachment,
		Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
		Unmanaged.passUnretained(kCFBooleanTrue).toOpaque(),
	)
	return copy
}
