import AVFoundation
import CoreMedia
import SwiftUI

struct AVSampleBufferView: CALayerRepresentable {
	var frameSource: any FrameSource

	var contentsGravity: CALayerContentsGravity = .resizeAspect

	func makeCALayer(context: Context) -> AVSampleBufferDisplayLayer {
		AVSampleBufferDisplayLayer()
	}

	func updateCALayer(_ layer: CALayerType, context: Context) {
		// Also set the underlying contentsGravity for completeness
		layer.contentsGravity = self.contentsGravity

		// Drive frame enqueuing via the coordinator
		context.coordinator.update(layer: layer, frameSource: frameSource)
	}

	func makeCoordinator() -> Coordinator {
		Coordinator()
	}

	@MainActor
	final class Coordinator {
		var layer: AVSampleBufferDisplayLayer?
		var frameSource: (any FrameSource)?
		var controlTimebase: CMTimebase?

		var framesTask: Task<Void, Never>?
		var isTimebaseSynchronized: Bool = false

		func update(layer: AVSampleBufferDisplayLayer, frameSource: any FrameSource) {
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
					timebaseOut: &timebase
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
				for await frame in frameSource.frames() {
					switch frame {
					case .audio:
						continue
					case let .video(frame):
						guard let sampleBuffer = frame.sampleBuffer else { 
							continue 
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
