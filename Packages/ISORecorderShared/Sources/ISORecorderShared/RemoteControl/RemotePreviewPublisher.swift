import CoreImage
import CoreMedia
import CoreVideo
import Dependencies
import Foundation
import NDI

struct RemotePreviewConfiguration: Sendable {
	var maximumDimensions = CGSize(width: 640, height: 360)
	var framesPerSecond = 2.0
	var pixelFormat = kCVPixelFormatType_32BGRA
	func dimensions(for size: CGSize) -> CGSize {
		let scale = min(1, maximumDimensions.width / size.width, maximumDimensions.height / size.height)
		return CGSize(width: max(2, floor(size.width * scale / 2) * 2), height: max(2, floor(size.height * scale / 2) * 2))
	}
}

/// Owns all mutable conversion state and synchronous SDK sends on a dedicated queue.
private final class PreviewWorker: @unchecked Sendable {
	private let queue = DispatchQueue(label: "ISORecorder.remote-preview", qos: .utility)
	private let sender: NDISender
	private let configuration: RemotePreviewConfiguration
	private var context: CIContext?
	private var pool: CVPixelBufferPool?
	private var dimensions: CGSize?
	let name: String

	init?(name: String, configuration: RemotePreviewConfiguration) {
		guard let sender = NDISender(name: name) else { return nil }
		self.sender = sender; self.configuration = configuration
		self.name = sender.sourceName() ?? name
	}

	func receiverCount() async -> Int {
		await withCheckedContinuation { continuation in
			queue.async { continuation.resume(returning: self.sender.connectionCount()) }
		}
	}

	func connectionCounts(clock: any Clock<Duration>) -> AsyncStream<Int> {
		let timer = clock.timer(interval: .milliseconds(250))
		let (stream, continuation) = AsyncStream<Int>.makeStream(bufferingPolicy: .bufferingNewest(1))
		let task = Task { [weak self] in
			var previous: Int?
			for await _ in timer {
				guard let count = await self?.receiverCount(), !Task.isCancelled else { break }
				if count != previous { continuation.yield(count); previous = count }
			}
			continuation.finish()
		}
		continuation.onTermination = { _ in task.cancel() }
		return stream
	}

	func releaseBuffers() async {
		await withCheckedContinuation { continuation in
			queue.async {
				self.pool = nil; self.context = nil; self.dimensions = nil
				continuation.resume()
			}
		}
	}

	func send(_ frame: any VideoFrame) async throws {
		let timecode = NDITimecode.now
		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
			queue.async {
				do {
					guard self.sender.connectionCount() > 0,
					      let sample = frame.sampleBuffer, let imageBuffer = sample.imageBuffer else { continuation.resume(); return }
					let image = CIImage(cvPixelBuffer: imageBuffer)
					let size = self.configuration.dimensions(for: image.extent.size)
					if self.dimensions != size {
						var pool: CVPixelBufferPool?
						let status = CVPixelBufferPoolCreate(nil, nil, [
							kCVPixelBufferWidthKey: Int(size.width), kCVPixelBufferHeightKey: Int(size.height),
							kCVPixelBufferPixelFormatTypeKey: self.configuration.pixelFormat,
							kCVPixelBufferIOSurfacePropertiesKey: [:],
						] as CFDictionary, &pool)
						guard status == kCVReturnSuccess else { throw PreviewConversionError(status: status) }
						self.pool = pool; self.dimensions = size
					}
					var buffer: CVPixelBuffer?
					let status = CVPixelBufferPoolCreatePixelBuffer(nil, self.pool!, &buffer)
					guard status == kCVReturnSuccess, let buffer else { throw PreviewConversionError(status: status) }
					if self.context == nil { self.context = CIContext(options: [.cacheIntermediates: false]) }
					let scaled = image.transformed(by: .init(scaleX: size.width / image.extent.width, y: size.height / image.extent.height))
					self.context!.render(scaled, to: buffer)
					try self.sender.send(NDISendVideoFrame(pixelBuffer: buffer, frameRate: CMTime(seconds: self.configuration.framesPerSecond, preferredTimescale: 1000), timecode: timecode))
					continuation.resume()
				} catch { continuation.resume(throwing: error) }
			}
		}
	}
}

private struct PreviewConversionError: Error { let status: CVReturn }

@MainActor
final class RemotePreviewPublisher {
	@Dependency(\.continuousClock) private var clock
	let sourceID: ConnectionID
	let name: String
	private(set) var aspectRatio: Double = 16 / 9
	private var monitor: Task<Void, Never>?
	private var frames: Task<Void, Never>?
	private let worker: PreviewWorker
	private let source: any FrameSource
	private let configuration: RemotePreviewConfiguration

	init?(instanceID: UUID, sourceID: UUID, source: any FrameSource, configuration: RemotePreviewConfiguration = .init()) {
		guard let worker = PreviewWorker(name: "ISORecorder \(instanceID.uuidString) \(sourceID.uuidString)", configuration: configuration) else {
			log.warning("NDI preview sender unavailable for \(sourceID)")
			return nil
		}
		self.worker = worker; name = worker.name; self.sourceID = source.id; self.source = source; self.configuration = configuration
		let counts = worker.connectionCounts(clock: clock)
		monitor = Task { [weak self] in
			for await count in counts {
				guard !Task.isCancelled else { return }
				await self?.setDemand(count > 0)
			}
		}
	}

	func setDemand(_ active: Bool) async {
		if active, frames == nil {
			let source = source, worker = worker, clock = clock
			let interval = Duration.seconds(1 / configuration.framesPerSecond)
			frames = Task { [weak self] in
				let elapsed = elapsedTime(clock: clock)
				var next = Duration.zero
				let deliveries = await source.frames(bufferingPolicy: .lowLatency)
				for await delivery in deliveries {
					guard !Task.isCancelled else { break }
					guard case let .video(frame) = delivery.frame, elapsed() >= next else { continue }
					next = elapsed() + interval
					if frame.resolution.height > 0 { self?.aspectRatio = frame.resolution.width / frame.resolution.height }
					do { try await worker.send(frame) }
					catch { log.error("Couldn’t publish NDI preview", error) }
				}
			}
		} else if !active, let frames {
			self.frames = nil; frames.cancel()
			await frames.value
			await worker.releaseBuffers()
		}
	}

	func stop() { monitor?.cancel(); monitor = nil; frames?.cancel(); frames = nil }
	deinit { monitor?.cancel(); frames?.cancel() }
}

func elapsedTime(clock: some Clock<Duration>) -> @Sendable () -> Duration {
	let start = clock.now
	return { start.duration(to: clock.now) }
}
