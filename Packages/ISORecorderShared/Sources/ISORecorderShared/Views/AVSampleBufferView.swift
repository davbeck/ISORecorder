import AVFoundation
import CoreMedia
import SwiftUI

@MainActor
protocol AVSampleBufferPreviewRendering: AnyObject {
	var error: (any Error)? { get }
	var isReadyForMoreMediaData: Bool { get }
	var requiresFlushToResumeDecoding: Bool { get }

	func enqueue(_ sampleBuffer: CMSampleBuffer)
	func flush()
}

extension AVSampleBufferVideoRenderer: AVSampleBufferPreviewRendering {}

struct AVSampleBufferView: CALayerRepresentable {
	var frameSource: any FrameSource
	@Binding var resolution: CGSize?

	var videoGravity: AVLayerVideoGravity = .resizeAspect

	func makeCALayer(context: Context) -> AVSampleBufferDisplayLayer {
		AVSampleBufferDisplayLayer()
	}

	func updateCALayer(_ layer: CALayerType, context: Context) {
		layer.videoGravity = self.videoGravity

		// Drive frame enqueuing via the coordinator
		context.coordinator.update(
			layer: layer,
			frameSource: frameSource,
			resolution: $resolution,
		)
	}

	static func dismantleCALayer(_ layer: CALayerType, coordinator: Coordinator) {
		coordinator.dismantle(layer: layer)
	}

	func makeCoordinator() -> Coordinator {
		Coordinator(resolution: $resolution)
	}

	@MainActor
	final class Coordinator {
		var layer: AVSampleBufferDisplayLayer?
		var frameSource: (any FrameSource)?
		var controlTimebase: CMTimebase?
		var resolution: Binding<CGSize?>

		var framesTask: Task<Void, Never>?
		var isTimebaseSynchronized: Bool = false

		init(resolution: Binding<CGSize?>) {
			self.resolution = resolution
		}

		func update(
			layer: AVSampleBufferDisplayLayer,
			frameSource: any FrameSource,
			resolution: Binding<CGSize?>,
		) {
			self.resolution = resolution

			guard layer != self.layer || frameSource.id != self.frameSource?.id else {
				return
			}

			self.framesTask?.cancel()
			self.framesTask = nil

			if let previousLayer = self.layer, previousLayer !== layer {
				self.reset(layer: previousLayer)
			}

			self.layer = layer
			self.frameSource = frameSource
			self.isTimebaseSynchronized = false

			// Reset the display layer when switching sources/layers
			layer.sampleBufferRenderer.flush(removingDisplayedImage: true)

			// Log any existing errors
			if let error = layer.sampleBufferRenderer.error {
				log.error("AVSampleBufferDisplayLayer error", error)
			}

			// Create a control timebase for the layer
			if self.controlTimebase == nil {
				var timebase: CMTimebase?
				let status = CMTimebaseCreateWithSourceClock(
					allocator: kCFAllocatorDefault,
					sourceClock: CMClockGetHostTimeClock(),
					timebaseOut: &timebase,
				)

				if status == noErr {
					self.controlTimebase = timebase
				} else {
					log.error("Failed to create control timebase with status: \(status)")
				}
			}

			// Set the timebase on the layer, but don't start it yet
			// We'll synchronize it with the first frame's PTS
			if let timebase = self.controlTimebase {
				layer.controlTimebase = timebase
			}

			self.framesTask = Task { [weak self, weak layer] in
				let frames = await frameSource.frames(bufferingPolicy: .lowLatency)
				for await delivery in frames {
					guard !Task.isCancelled, let self, let layer else {
						break
					}

					switch delivery.frame {
					case .audio, .boundary:
						continue
					case let .video(frame):
						self.display(
							frame,
							renderer: layer.sampleBufferRenderer,
						)
					}
				}
			}
		}

		@discardableResult
		func display(
			_ frame: any VideoFrame,
			renderer: any AVSampleBufferPreviewRendering,
		) -> Bool {
			if renderer.requiresFlushToResumeDecoding {
				renderer.flush()
				self.isTimebaseSynchronized = false
			}

			guard renderer.isReadyForMoreMediaData else {
				return false
			}
			guard let sampleBuffer = frame.sampleBuffer else {
				return false
			}

			if self.resolution.wrappedValue != frame.resolution {
				self.resolution.wrappedValue = frame.resolution
			}

			if !self.isTimebaseSynchronized, let timebase = self.controlTimebase {
				CMTimebaseSetTime(timebase, time: frame.presentationTime)
				CMTimebaseSetRate(timebase, rate: 1.0)
				self.isTimebaseSynchronized = true
			}

			renderer.enqueue(sampleBuffer)

			if let error = renderer.error {
				log.error("AVSampleBufferDisplayLayer enqueue error", error)
			}

			return true
		}

		func dismantle(layer: AVSampleBufferDisplayLayer) {
			self.framesTask?.cancel()
			self.framesTask = nil
			self.frameSource = nil
			self.isTimebaseSynchronized = false
			self.reset(layer: layer)
			self.layer = nil
			self.controlTimebase = nil
		}

		private func reset(layer: AVSampleBufferDisplayLayer) {
			if let timebase = layer.controlTimebase {
				CMTimebaseSetRate(timebase, rate: 0)
			}
			layer.controlTimebase = nil
			layer.sampleBufferRenderer.flush(removingDisplayedImage: true)
		}
	}
}
