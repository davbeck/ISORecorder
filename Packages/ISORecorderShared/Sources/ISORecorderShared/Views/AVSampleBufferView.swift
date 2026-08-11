import AVFoundation
import CoreMedia
import SwiftUI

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

			self.layer = layer
			self.frameSource = frameSource
			self.isTimebaseSynchronized = false

			// Reset the display layer when switching sources/layers
			layer.sampleBufferRenderer.flush()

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

			self.framesTask?.cancel()
			self.framesTask = Task {
				let frames = await frameSource.frames(bufferingPolicy: .lowLatency)
				for await delivery in frames {
					switch delivery.frame {
					case .audio, .boundary:
						continue
					case let .video(frame):
						guard let sampleBuffer = frame.sampleBuffer else {
							continue
						}
						if self.resolution.wrappedValue != frame.resolution {
							self.resolution.wrappedValue = frame.resolution
						}

						let pts = frame.presentationTime

						// Synchronize the timebase with the first frame's presentation time
						if !self.isTimebaseSynchronized, let timebase = self.controlTimebase {
							CMTimebaseSetTime(timebase, time: pts)
							CMTimebaseSetRate(timebase, rate: 1.0)
							self.isTimebaseSynchronized = true
						}

						layer.sampleBufferRenderer.enqueue(sampleBuffer)

						// Check for errors after enqueueing
						if let error = layer.sampleBufferRenderer.error {
							log.error("AVSampleBufferDisplayLayer enqueue error", error)
						}
					}
				}
			}
		}
	}
}
