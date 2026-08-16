import CoreMedia
import CustomDump
import Dependencies
import Foundation
import Sharing
import Synchronization
import Testing
@testable import ISORecorderShared

@Suite(
	"StreamSession",
	.serialized,
	.dependency(\.continuousClock, TestClock()),
	.timeLimit(.minutes(2)),
)
struct StreamSessionTests {
	@Shared(.configuration) var configuration

	// MARK: - Video Codec Tests

	@Test
	func h264VideoCodec() async throws {
		try await testVideoCodec(.h264, expectedCodecName: "h264")
	}

	@Test
	func hevcVideoCodec() async throws {
		try await testVideoCodec(.hevc, expectedCodecName: "hevc")
	}

	@Test
	func hevcEncodesNDIUYVYFrames() async throws {
		try await testVideoCodec(
			.hevc,
			expectedCodecName: "hevc",
			pixelFormat: kCVPixelFormatType_422YpCbCr8,
			quality: .constantHigh,
		)
	}

	@Test
	func hevcWithAlphaVideoCodec() async throws {
		try await testVideoCodec(.hevcWithAlpha, expectedCodecName: "hevc")
	}

	@Test
	func proRes422ProxyCodec() async throws {
		try await testVideoCodec(.proRes422Proxy, expectedCodecName: "prores")
	}

	@Test
	func proRes422LTCodec() async throws {
		try await testVideoCodec(.proRes422LT, expectedCodecName: "prores")
	}

	@Test
	func proRes422Codec() async throws {
		try await testVideoCodec(.proRes422, expectedCodecName: "prores")
	}

	@Test
	func proRes422HQCodec() async throws {
		try await testVideoCodec(.proRes422HQ, expectedCodecName: "prores")
	}

	@Test
	func proRes4444Codec() async throws {
		try await testVideoCodec(.proRes4444, expectedCodecName: "prores")
	}

	@Test
	func proRes4444XQCodec() async throws {
		try await testVideoCodec(.appleProRes4444XQ, expectedCodecName: "prores")
	}

	@Test
	func writerFinishReturnsAfterAssetIsComplete() async throws {
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)

		try await withDependencies {
			$0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let writer = try VideoWriterSession(
				startTime: CMTime(value: 30, timescale: 30),
				name: "Finalization",
				size: CGSize(width: 1920, height: 1080),
				expectedFrameRate: 30,
				encodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				recordingDirectory: localTempDir,
			)
			#expect(writer.assetWriter.initialMovieFragmentInterval == CMTime(seconds: 10, preferredTimescale: 30))
			#expect(writer.assetWriter.movieFragmentInterval == CMTime(seconds: 10, preferredTimescale: 30))
			#expect(writer.outputURL.pathExtension == "mov")
			#expect(writer.workingURL.pathExtension == "partial")
			#expect(writer.assetWriter.outputURL == writer.workingURL)
			#expect(!FileManager.default.fileExists(atPath: writer.outputURL.path))

			for index in 0 ..< 3 {
				let frame = TestVideoFrame(
					presentationTime: CMTime(value: CMTimeValue(30 + index), timescale: 30),
				)
				try await writer.appendVideo(#require(frame.sampleBuffer))
			}

			try await writer.finish(at: CMTime(value: 33, timescale: 30))

			#expect(writer.assetWriter.status == .completed)
			#expect(FileManager.default.fileExists(atPath: writer.outputURL.path))
			#expect(!FileManager.default.fileExists(atPath: writer.workingURL.path))
		}

		let movFile = try findOutputFile(in: localTempDir, extension: "mov")
		let validator = FFprobeValidator()
		#expect(try await validator.validateIntegrity(movFile))
	}

	@Test
	func writerReadinessWaitSleepsAndTimesOut() async {
		let clock = TestClock()
		let start = clock.now
		let readinessChecks = Mutex(0)
		let task = Task {
			try await WriterSession.waitUntilReady(
				isReady: {
					readinessChecks.withLock { $0 += 1 }
					return false
				},
				checkWritable: {},
				elapsed: { start.duration(to: clock.now) },
				sleep: { try await clock.sleep(for: $0) },
			)
		}

		await Task.megaYield()
		#expect(readinessChecks.withLock { $0 } == 1)

		await clock.advance(by: WriterSession.inputReadinessTimeout)
		do {
			try await task.value
			Issue.record("Expected writer readiness to time out")
		} catch WriterSession.Error.inputBackpressureTimedOut {
		} catch {
			Issue.record("Unexpected writer readiness error: \(error)")
		}
		#expect(readinessChecks.withLock { $0 } > 1)
	}

	@Test
	func writerReadinessWaitReturnsWhenInputRecovers() async throws {
		let clock = TestClock()
		let start = clock.now
		let isReady = Mutex(false)
		let task = Task {
			try await WriterSession.waitUntilReady(
				isReady: { isReady.withLock { $0 } },
				checkWritable: {},
				elapsed: { start.duration(to: clock.now) },
				sleep: { try await clock.sleep(for: $0) },
			)
		}

		await Task.megaYield()
		isReady.withLock { $0 = true }
		await clock.advance(by: WriterSession.inputReadinessPollInterval)

		try await task.value
	}

	@Test
	func writerReadinessWaitUsesElapsedTimeAfterOversleptWake() async {
		let clock = TestClock()
		let start = clock.now
		let sleepDurations = Mutex<[Duration]>([])

		do {
			try await WriterSession.waitUntilReady(
				isReady: { false },
				checkWritable: {},
				elapsed: { start.duration(to: clock.now) },
				sleep: { duration in
					sleepDurations.withLock { $0.append(duration) }
					await clock.advance(by: WriterSession.inputReadinessTimeout + .seconds(1))
				},
			)
			Issue.record("Expected writer readiness to time out")
		} catch WriterSession.Error.inputBackpressureTimedOut {
		} catch {
			Issue.record("Unexpected writer readiness error: \(error)")
		}

		expectNoDifference(
			sleepDurations.withLock { $0 },
			[WriterSession.inputReadinessPollInterval],
		)
	}

	@Test
	func completedRecordingRemainsQuarantinedWhenPublishingFails() async throws {
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)

		let workingURL = try await withDependencies {
			$0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let writer = try VideoWriterSession(
				startTime: CMTime(value: 30, timescale: 30),
				name: "Quarantine",
				size: CGSize(width: 320, height: 180),
				expectedFrameRate: 30,
				encodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				recordingDirectory: localTempDir,
			)
			for index in 0 ..< 3 {
				let frame = TestVideoFrame(
					presentationTime: CMTime(value: CMTimeValue(30 + index), timescale: 30),
					resolution: CGSize(width: 320, height: 180),
				)
				try await writer.appendVideo(#require(frame.sampleBuffer))
			}

			try Data().write(to: writer.outputURL)
			do {
				try await writer.finish(at: CMTime(value: 33, timescale: 30))
				Issue.record("Expected the existing destination to prevent publishing")
			} catch {}
			#expect(writer.assetWriter.status == .completed)
			return writer.workingURL
		}

		#expect(FileManager.default.fileExists(atPath: workingURL.path))
		#expect(try await FFprobeValidator().validateIntegrity(workingURL))
	}

	// MARK: - Audio Format Tests

	@Test
	func aacAudioFormat() async throws {
		try await testAudioFormat(.aac(bitrate: 128_000), expectedCodecName: "aac")
	}

	@Test
	func aacResamplesUnsupportedHighSampleRate() async throws {
		try await testAudioFormat(
			.aac(bitrate: 128_000),
			expectedCodecName: "aac",
			inputSampleRate: 96000,
			expectedOutputSampleRate: 48000,
		)
	}

	@Test
	func pcmAudioFormat() async throws {
		try await testAudioFormat(.pcm, expectedCodecName: "pcm_s24le")
	}

	@Test
	func pcmPreservesHighSampleRate() async throws {
		try await testAudioFormat(
			.pcm,
			expectedCodecName: "pcm_s24le",
			inputSampleRate: 96000,
			expectedOutputSampleRate: 96000,
		)
	}

	// MARK: - Integration Tests

	@Test
	func stopWaitsForCurrentAndRotatedFiles() async throws {
		let mockSource = MockFrameSource(hasAudio: false, hasVideo: true)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)

		let dateCounter = Mutex<Int>(0)
		let baseDate = Date(timeIntervalSince1970: 1_000_000)
		await withDependencies {
			$0.date = DateGenerator {
				let offset = dateCounter.withLock { value -> Int in
					defer { value += 1 }
					return value
				}
				return baseDate.addingTimeInterval(Double(offset))
			}
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let session = StreamSession(
				connectionID: .ndi(name: "Test"),
				frameSource: mockSource,
				activeItem: "Finalization",
				videoEncodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				audioEncodingConfig: AudioEncodingConfig(),
				recordingDirectory: localTempDir,
			)

			await session.start()

			for index in 0 ..< 4 {
				mockSource.send(.video(TestVideoFrame(
					presentationTime: CMTime(value: CMTimeValue(30 + index), timescale: 30),
				)))
			}
			_ = await session.infoPublisher
				.compactMap { $0.videoInfo?.lastTime }
				.first(where: { $0 >= CMTime(value: 34, timescale: 30) })

			await session.chop()

			for index in 0 ..< 4 {
				mockSource.send(.video(TestVideoFrame(
					presentationTime: CMTime(value: CMTimeValue(60 + index), timescale: 30),
				)))
			}
			_ = await session.infoPublisher
				.compactMap { $0.videoInfo?.lastTime }
				.first(where: { $0 >= CMTime(value: 64, timescale: 30) })

			await session.stop()
		}

		let movFiles = try findAllOutputFiles(in: localTempDir, extension: "mov")
		#expect(movFiles.count == 2)

		let validator = FFprobeValidator()
		for movFile in movFiles {
			#expect(try await validator.validateIntegrity(movFile))
		}
	}

	@Test
	func stopDrainsFramesAlreadyAcceptedBySource() async throws {
		let mockSource = MockFrameSource(hasAudio: false, hasVideo: true)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)

		await withDependencies {
			$0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let session = StreamSession(
				connectionID: .ndi(name: "Test"),
				frameSource: mockSource,
				activeItem: "Drain",
				videoEncodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				audioEncodingConfig: AudioEncodingConfig(),
				recordingDirectory: localTempDir,
			)

			await session.start()
			for index in 0 ..< 100 {
				mockSource.send(.video(TestVideoFrame(
					presentationTime: CMTime(value: CMTimeValue(30 + index), timescale: 30),
					resolution: CGSize(width: 320, height: 180),
				)))
			}
			await session.stop()
		}

		let movFile = try findOutputFile(in: localTempDir, extension: "mov")
		let result = try await FFprobeValidator().probe(movFile)
		#expect(result.streams.first { $0.codecType == "video" }?.frameCount == 100)
		#expect(try await FFprobeValidator().validateIntegrity(movFile))
	}

	@Test
	func stopTimesOutWhenSourceDoesNotDeliverDrainBoundary() async {
		let source = ControlledBoundaryFrameSource(bufferLimit: 1)
		source.automaticallyDeliverBoundaries = false
		let clock = TestClock()

		await withDependencies {
			$0.continuousClock = clock
		} operation: {
			let session = StreamSession(
				connectionID: source.id,
				frameSource: source,
				activeItem: "Drain",
				videoEncodingConfig: VideoEncodingConfig(),
				audioEncodingConfig: AudioEncodingConfig(),
			)

			await session.start()
			let stopTask = Task { await session.stop() }
			while source.boundaryIDs.isEmpty {
				await Task.yield()
			}
			await Task.megaYield()
			await clock.advance(by: StreamSession.stopDrainTimeout)
			await stopTask.value

			let info = await session.info
			#expect(info.wasInterrupted)
		}
	}

	@Test
	func droppedStopBoundaryIsAppliedBeforeItsReplacementFrame() async throws {
		let source = ControlledBoundaryFrameSource(bufferLimit: 1, gateFirstTwoDeliveries: true)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)

		await withDependencies {
			$0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let session = StreamSession(
				connectionID: source.id,
				frameSource: source,
				activeItem: "Drain",
				videoEncodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				audioEncodingConfig: AudioEncodingConfig(),
				recordingDirectory: localTempDir,
			)

			await session.start()
			source.send(.video(TestVideoFrame(
				presentationTime: CMTime(value: 30, timescale: 30),
				resolution: CGSize(width: 320, height: 180),
			)))
			await source.firstDeliveryStarted.wait()

			let stopTask = Task { await session.stop() }
			while source.boundaryIDs.isEmpty {
				await Task.yield()
			}
			source.send(
				.video(TestVideoFrame(
					presentationTime: CMTime(value: 31, timescale: 30),
					resolution: CGSize(width: 320, height: 180),
				)),
				delayingDropCallback: true,
			)

			source.firstDeliveryRelease.open()
			await source.secondDeliveryStarted.wait()
			source.deliverPendingDrop()
			source.secondDeliveryRelease.open()
			await stopTask.value
		}

		let movFile = try findOutputFile(in: localTempDir, extension: "mov")
		let result = try await FFprobeValidator().probe(movFile)
		#expect(result.streams.first { $0.codecType == "video" }?.frameCount == 1)
		#expect(try await FFprobeValidator().validateIntegrity(movFile))
	}

	@Test
	func droppedBoundaryWaitsForDequeuedPreBoundaryFrame() async throws {
		let source = ControlledBoundaryFrameSource(bufferLimit: 1, gateFirstTwoDeliveries: true)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)
		let dateCounter = Mutex(0)
		let baseDate = Date(timeIntervalSince1970: 1_000_000)

		await withDependencies {
			$0.date = DateGenerator {
				baseDate.addingTimeInterval(Double(dateCounter.withLock { counter in
					defer { counter += 1 }
					return counter
				}))
			}
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let videoConfig = VideoEncodingConfig(codec: .h264, quality: .constantMedium)
			let audioConfig = AudioEncodingConfig()
			let session = StreamSession(
				connectionID: source.id,
				frameSource: source,
				activeItem: "Before",
				videoEncodingConfig: videoConfig,
				audioEncodingConfig: audioConfig,
				recordingDirectory: localTempDir,
				activeItemID: UUID(),
			)

			await session.start()
			source.send(.video(TestVideoFrame(
				presentationTime: CMTime(value: 30, timescale: 30),
				resolution: CGSize(width: 320, height: 180),
			)))
			await source.firstDeliveryStarted.wait()

			await session.update(
				activeItem: "After",
				videoEncodingConfig: videoConfig,
				audioEncodingConfig: audioConfig,
				recordingOutputMode: .separateFiles,
				recordingDirectory: localTempDir,
				activeItemID: UUID(),
			)
			source.send(
				.video(TestVideoFrame(
					presentationTime: CMTime(value: 31, timescale: 30),
					resolution: CGSize(width: 320, height: 180),
				)),
				delayingDropCallback: true,
			)
			source.deliverPendingDrop()
			source.firstDeliveryRelease.open()

			await source.secondDeliveryStarted.wait()
			source.secondDeliveryRelease.open()
			_ = await session.infoPublisher.first {
				($0.videoInfo?.lastTime ?? .zero) >= CMTime(value: 32, timescale: 30)
			}
			await session.stop()
		}

		let movFiles = try findAllOutputFiles(in: localTempDir, extension: "mov")
		let beforeFile = try #require(movFiles.first { $0.lastPathComponent.contains("Before") })
		let afterFile = try #require(movFiles.first { $0.lastPathComponent.contains("After") })
		let validator = FFprobeValidator()
		#expect(try await validator.probe(beforeFile).streams.first { $0.codecType == "video" }?.frameCount == 1)
		#expect(try await validator.probe(afterFile).streams.first { $0.codecType == "video" }?.frameCount == 1)
		#expect(try await validator.validateIntegrity(beforeFile))
		#expect(try await validator.validateIntegrity(afterFile))
	}

	@Test
	func updateDuringStopCannotRetagAcceptedFrames() async throws {
		let source = ControlledBoundaryFrameSource(bufferLimit: 2, gateFirstTwoDeliveries: true)
		source.automaticallyDeliverBoundaries = false
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)

		await withDependencies {
			$0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let videoConfig = VideoEncodingConfig(codec: .h264, quality: .constantMedium)
			let audioConfig = AudioEncodingConfig()
			let session = StreamSession(
				connectionID: source.id,
				frameSource: source,
				activeItem: "Old",
				videoEncodingConfig: videoConfig,
				audioEncodingConfig: audioConfig,
				recordingDirectory: localTempDir,
				activeItemID: UUID(),
			)

			await session.start()
			source.send(.video(TestVideoFrame(
				presentationTime: CMTime(value: 30, timescale: 30),
				resolution: CGSize(width: 320, height: 180),
			)))
			await source.firstDeliveryStarted.wait()

			let stopTask = Task { await session.stop() }
			while source.boundaryIDs.isEmpty {
				await Task.yield()
			}
			await session.update(
				activeItem: "After",
				videoEncodingConfig: videoConfig,
				audioEncodingConfig: audioConfig,
				recordingOutputMode: .separateFiles,
				recordingDirectory: localTempDir,
				activeItemID: UUID(),
			)

			source.secondDeliveryRelease.open()
			source.firstDeliveryRelease.open()
			source.deliverBoundary(id: source.boundaryIDs[0])
			await stopTask.value
		}

		let movFiles = try findAllOutputFiles(in: localTempDir, extension: "mov")
		#expect(movFiles.count == 1)
		#expect(movFiles[0].lastPathComponent.contains("Old"))
		#expect(!movFiles[0].lastPathComponent.contains("After"))
	}

	@Test
	func itemChangeFollowsFramesAlreadyAcceptedBySource() async throws {
		let mockSource = MockFrameSource(hasAudio: false, hasVideo: true)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)
		let dateCounter = Mutex<Int>(0)
		let baseDate = Date(timeIntervalSince1970: 1_000_000)

		await withDependencies {
			$0.date = DateGenerator {
				let offset = dateCounter.withLock { value -> Int in
					defer { value += 1 }
					return value
				}
				return baseDate.addingTimeInterval(Double(offset))
			}
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let videoConfig = VideoEncodingConfig(codec: .h264, quality: .constantMedium)
			let audioConfig = AudioEncodingConfig()
			let session = StreamSession(
				connectionID: .ndi(name: "Test"),
				frameSource: mockSource,
				activeItem: "Before",
				videoEncodingConfig: videoConfig,
				audioEncodingConfig: audioConfig,
				recordingDirectory: localTempDir,
				activeItemID: UUID(),
			)

			await session.start()
			for index in 0 ..< 80 {
				mockSource.send(.video(TestVideoFrame(
					presentationTime: CMTime(value: CMTimeValue(30 + index), timescale: 30),
					resolution: CGSize(width: 320, height: 180),
				)))
			}

			await session.update(
				activeItem: "After",
				videoEncodingConfig: videoConfig,
				audioEncodingConfig: audioConfig,
				recordingOutputMode: .separateFiles,
				recordingDirectory: localTempDir,
				activeItemID: UUID(),
			)

			for index in 80 ..< 100 {
				mockSource.send(.video(TestVideoFrame(
					presentationTime: CMTime(value: CMTimeValue(30 + index), timescale: 30),
					resolution: CGSize(width: 320, height: 180),
				)))
			}
			await session.stop()
		}

		let movFiles = try findAllOutputFiles(in: localTempDir, extension: "mov")
		let beforeFile = try #require(movFiles.first { $0.lastPathComponent.contains("Before") })
		let afterFile = try #require(movFiles.first { $0.lastPathComponent.contains("After") })
		let validator = FFprobeValidator()
		#expect(try await validator.probe(beforeFile).streams.first { $0.codecType == "video" }?.frameCount == 80)
		#expect(try await validator.probe(afterFile).streams.first { $0.codecType == "video" }?.frameCount == 20)
		#expect(try await validator.validateIntegrity(beforeFile))
		#expect(try await validator.validateIntegrity(afterFile))
	}

	@Test
	func outOfOrderBoundaryDeliveryCannotRegressItemIdentity() async throws {
		let source = ControlledBoundaryFrameSource(bufferLimit: 16)
		source.automaticallyDeliverBoundaries = false
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)
		let dateCounter = Mutex<Int>(0)
		let baseDate = Date(timeIntervalSince1970: 1_000_000)

		await withDependencies {
			$0.date = DateGenerator {
				let offset = dateCounter.withLock { value -> Int in
					defer { value += 1 }
					return value
				}
				return baseDate.addingTimeInterval(Double(offset))
			}
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let videoConfig = VideoEncodingConfig(codec: .h264, quality: .constantMedium)
			let audioConfig = AudioEncodingConfig()
			let session = StreamSession(
				connectionID: source.id,
				frameSource: source,
				activeItem: "Old",
				videoEncodingConfig: videoConfig,
				audioEncodingConfig: audioConfig,
				recordingDirectory: localTempDir,
				activeItemID: UUID(),
			)

			await session.start()
			for index in 0 ..< 3 {
				source.send(.video(TestVideoFrame(
					presentationTime: CMTime(value: CMTimeValue(30 + index), timescale: 30),
					resolution: CGSize(width: 320, height: 180),
				)))
			}
			_ = await session.infoPublisher.first {
				($0.videoInfo?.lastTime ?? .zero) >= CMTime(value: 33, timescale: 30)
			}

			await session.update(
				activeItem: "First",
				videoEncodingConfig: videoConfig,
				audioEncodingConfig: audioConfig,
				recordingOutputMode: .separateFiles,
				recordingDirectory: localTempDir,
				activeItemID: UUID(),
			)
			await session.update(
				activeItem: "Second",
				videoEncodingConfig: videoConfig,
				audioEncodingConfig: audioConfig,
				recordingOutputMode: .separateFiles,
				recordingDirectory: localTempDir,
				activeItemID: UUID(),
			)
			let boundaries = source.boundaryIDs
			#expect(boundaries.count == 2)
			source.deliverBoundary(id: boundaries[1])
			source.deliverBoundary(id: boundaries[0])
			for index in 3 ..< 6 {
				source.send(.video(TestVideoFrame(
					presentationTime: CMTime(value: CMTimeValue(30 + index), timescale: 30),
					resolution: CGSize(width: 320, height: 180),
				)))
			}
			source.automaticallyDeliverBoundaries = true
			await session.stop()
		}

		let movFiles = try findAllOutputFiles(in: localTempDir, extension: "mov")
		#expect(movFiles.contains { $0.lastPathComponent.contains("Old") })
		#expect(movFiles.contains { $0.lastPathComponent.contains("Second") })
		#expect(!movFiles.contains { $0.lastPathComponent.contains("First") })
	}

	@Test
	func infoPublisherPublishesDurationWhileRecording() async throws {
		let mockSource = MockFrameSource(hasAudio: false, hasVideo: true)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)

		$configuration.withLock { $0.recordingDirectory = localTempDir }

		await withDependencies {
			$0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let session = StreamSession(
				connectionID: .ndi(name: "Test"),
				frameSource: mockSource,
				activeItem: "TestItem",
				videoEncodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				audioEncodingConfig: AudioEncodingConfig(),
			)

			let durationTask = Task {
				await session.infoPublisher
					.compactMap(\.duration)
					.first(where: { $0 > .zero })
			}

			await session.start()
			await Task.megaYield()

			for i in 0 ..< 2 {
				let time = CMTime(value: CMTimeValue(30 + i), timescale: 30)
				mockSource.send(.video(TestVideoFrame(presentationTime: time)))
			}

			let duration = await durationTask.value
			#expect(duration != nil)

			await session.stop()
		}
	}

	@Test
	func infoPublisherReportsVideoGaps() async throws {
		let mockSource = MockFrameSource(hasAudio: false, hasVideo: true)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)

		await withDependencies {
			$0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let session = StreamSession(
				connectionID: .ndi(name: "Test"),
				frameSource: mockSource,
				activeItem: "TestItem",
				videoEncodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				audioEncodingConfig: AudioEncodingConfig(),
				recordingDirectory: localTempDir,
			)
			let gapTask = Task {
				await session.infoPublisher.first(where: \.hasVideoGaps)
			}

			await session.start()

			for frameNumber in [30, 31, 33] {
				mockSource.send(.video(TestVideoFrame(
					presentationTime: CMTime(value: CMTimeValue(frameNumber), timescale: 30),
				)))
			}

			let info = await gapTask.value
			#expect(info?.hasVideoGaps == true)
			#expect(info?.videoState == .recording)

			await session.stop()
		}
	}

	@Test
	func sourceDropsAndConversionFailuresDoNotStopRecording() async throws {
		let mockSource = MockFrameSource(hasAudio: false, hasVideo: true)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)

		await withDependencies {
			$0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let session = StreamSession(
				connectionID: .ndi(name: "Test"),
				frameSource: mockSource,
				activeItem: "TestItem",
				videoEncodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				audioEncodingConfig: AudioEncodingConfig(),
				recordingDirectory: localTempDir,
			)

			await session.start()

			mockSource.send(drop: FrameSourceDrop(
				media: .video,
				cause: .capture,
				presentationTime: CMTime(value: 30, timescale: 30),
			))
			mockSource.send(.video(MissingSampleBufferVideoFrame(
				presentationTime: CMTime(value: 31, timescale: 30),
			)))
			for frameNumber in 32 ... 34 {
				mockSource.send(.video(TestVideoFrame(
					presentationTime: CMTime(value: CMTimeValue(frameNumber), timescale: 30),
					resolution: CGSize(width: 320, height: 180),
				)))
			}

			let info = await session.infoPublisher.first {
				$0.droppedVideoFrameCount == 2 && $0.videoState == .recording
			}
			#expect(info?.hasVideoGaps == true)
			#expect(info?.wasInterrupted == true)

			await session.stop()
		}

		let movFile = try findOutputFile(in: localTempDir, extension: "mov")
		let result = try await FFprobeValidator().probe(movFile)
		#expect(result.streams.first { $0.codecType == "video" }?.frameCount == 3)
		#expect(try await FFprobeValidator().validateIntegrity(movFile))
	}

	@Test
	func infoPublisherReportsAudioGaps() async throws {
		let mockSource = MockFrameSource(hasAudio: true, hasVideo: false)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)

		try await withDependencies {
			$0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let session = StreamSession(
				connectionID: .audioDevice(id: "audio"),
				frameSource: mockSource,
				activeItem: "TestItem",
				videoEncodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				audioEncodingConfig: AudioEncodingConfig(),
				recordingDirectory: localTempDir,
			)
			await session.start()

			let firstPresentationTime = CMTime(value: 48000, timescale: 48000)
			let firstFrame = TestAudioFrame(presentationTime: firstPresentationTime)
			let frameDuration = try #require(firstFrame.sampleBuffer).outputDuration
			let secondPresentationTime = firstPresentationTime + frameDuration
			let thirdPresentationTime = secondPresentationTime + frameDuration + frameDuration

			mockSource.send(.audio(firstFrame))
			mockSource.send(.audio(TestAudioFrame(presentationTime: secondPresentationTime)))
			mockSource.send(.audio(TestAudioFrame(presentationTime: thirdPresentationTime)))

			let info = await session.infoPublisher.first {
				$0.audioInfo?.lastTime ?? .zero >= thirdPresentationTime + frameDuration
			}
			#expect(info?.hasAudioGaps == true)
			#expect(info?.audioState == .recording)

			await session.stop()
		}
	}

	@Test
	func timestampRewindRotatesInsteadOfSuppressingFrames() async throws {
		let mockSource = MockFrameSource(hasAudio: false, hasVideo: true)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)
		let dateCounter = Mutex(0)
		let baseDate = Date(timeIntervalSince1970: 1_000_000)

		await withDependencies {
			$0.date = DateGenerator {
				baseDate.addingTimeInterval(Double(dateCounter.withLock { counter in
					defer { counter += 1 }
					return counter
				}))
			}
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let session = StreamSession(
				connectionID: .ndi(name: "Test"),
				frameSource: mockSource,
				activeItem: "TestItem",
				videoEncodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				audioEncodingConfig: AudioEncodingConfig(),
				recordingDirectory: localTempDir,
			)

			await session.start()
			for frameNumber in 300 ..< 303 {
				mockSource.send(.video(TestVideoFrame(
					presentationTime: CMTime(value: CMTimeValue(frameNumber), timescale: 30),
					resolution: CGSize(width: 320, height: 180),
				)))
			}
			_ = await session.infoPublisher.first {
				($0.videoInfo?.lastTime ?? .zero) >= CMTime(value: 303, timescale: 30)
			}

			for frameNumber in 0 ..< 3 {
				mockSource.send(.video(TestVideoFrame(
					presentationTime: CMTime(value: CMTimeValue(frameNumber), timescale: 30),
					resolution: CGSize(width: 320, height: 180),
				)))
			}
			let recoveredInfo = await session.infoPublisher.first {
				$0.wasInterrupted &&
					$0.videoInfo?.startTime == .zero &&
					($0.videoInfo?.lastTime ?? .zero) >= CMTime(value: 3, timescale: 30)
			}
			#expect(recoveredInfo?.videoState == .recording)
			await session.stop()
		}

		let movFiles = try findAllOutputFiles(in: localTempDir, extension: "mov")
		#expect(movFiles.count == 2)
		for movFile in movFiles {
			let result = try await FFprobeValidator().probe(movFile)
			#expect(result.streams.first { $0.codecType == "video" }?.frameCount == 3)
			#expect(try await FFprobeValidator().validateIntegrity(movFile))
		}
	}

	@Test
	func combinedRecordingFallsBackToVideoWhenAudioIsMissing() async throws {
		let mockSource = MockFrameSource(hasAudio: true, hasVideo: true)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)

		await withDependencies {
			$0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let session = StreamSession(
				connectionID: .videoDevice(id: "video", audioID: "audio"),
				frameSource: mockSource,
				activeItem: "TestItem",
				videoEncodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				audioEncodingConfig: AudioEncodingConfig(),
				recordingOutputMode: .combinedAudioVideo,
				recordingDirectory: localTempDir,
			)
			await session.start()

			for frameNumber in 0 ..< 30 {
				mockSource.send(.video(TestVideoFrame(
					presentationTime: CMTime(value: CMTimeValue(frameNumber), timescale: 30),
					resolution: CGSize(width: 16, height: 16),
				)))
			}

			let info = await session.infoPublisher.first {
				$0.audioState == .failed &&
					$0.videoState == .recording &&
					($0.videoInfo?.lastTime ?? .zero) >= CMTime(value: 30, timescale: 30)
			}
			#expect(info?.wasInterrupted == true)
			await session.stop()
		}

		let movFile = try findOutputFile(in: localTempDir, extension: "mov")
		let result = try await FFprobeValidator().probe(movFile)
		#expect(result.streams.first { $0.codecType == "video" }?.frameCount == 30)
		#expect(result.streams.contains { $0.codecType == "audio" } == false)
		#expect(try await FFprobeValidator().validateIntegrity(movFile))
	}

	@Test
	func combinedRecordingFallsBackToAudioWhenVideoIsMissing() async throws {
		let mockSource = MockFrameSource(hasAudio: true, hasVideo: true)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)

		await withDependencies {
			$0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let session = StreamSession(
				connectionID: .videoDevice(id: "video", audioID: "audio"),
				frameSource: mockSource,
				activeItem: "TestItem",
				videoEncodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				audioEncodingConfig: AudioEncodingConfig(),
				recordingOutputMode: .combinedAudioVideo,
				recordingDirectory: localTempDir,
			)
			await session.start()

			for frameNumber in 0 ..< 50 {
				mockSource.send(.audio(TestAudioFrame(
					presentationTime: CMTime(value: CMTimeValue(frameNumber), timescale: 50),
				)))
			}

			let info = await session.infoPublisher.first {
				$0.videoState == .failed &&
					$0.audioState == .recording &&
					($0.audioInfo?.lastTime ?? .zero) >= CMTime(value: 50, timescale: 50)
			}
			#expect(info?.wasInterrupted == true)
			await session.stop()
		}

		let m4aFile = try findOutputFile(in: localTempDir, extension: "m4a")
		let result = try await FFprobeValidator().probe(m4aFile)
		#expect(result.streams.contains { $0.codecType == "audio" && $0.codecName == "aac" })
		#expect(try await FFprobeValidator().validateIntegrity(m4aFile))
	}

	@Test
	func stopFlushesSubsecondPendingVideo() async throws {
		let mockSource = MockFrameSource(hasAudio: true, hasVideo: true)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)

		await withDependencies {
			$0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let session = StreamSession(
				connectionID: .videoDevice(id: "video", audioID: "audio"),
				frameSource: mockSource,
				activeItem: "TestItem",
				videoEncodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				audioEncodingConfig: AudioEncodingConfig(),
				recordingOutputMode: .combinedAudioVideo,
				recordingDirectory: localTempDir,
			)

			await session.start()
			for frameNumber in 0 ..< 10 {
				mockSource.send(.video(TestVideoFrame(
					presentationTime: CMTime(value: CMTimeValue(frameNumber), timescale: 30),
					resolution: CGSize(width: 320, height: 180),
				)))
			}
			while await session.pendingCombinedFrameCounts.video < 10 {
				await Task.yield()
			}

			await session.stop()
		}

		let movFile = try findOutputFile(in: localTempDir, extension: "mov")
		let result = try await FFprobeValidator().probe(movFile)
		#expect(result.streams.first { $0.codecType == "video" }?.frameCount == 10)
		#expect(result.streams.contains { $0.codecType == "audio" } == false)
		#expect(try await FFprobeValidator().validateIntegrity(movFile))
	}

	@Test
	func chopFlushesSubsecondPendingVideo() async throws {
		let mockSource = MockFrameSource(hasAudio: true, hasVideo: true)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)
		let dateCounter = Mutex(0)
		let baseDate = Date(timeIntervalSince1970: 1_000_000)

		await withDependencies {
			$0.date = DateGenerator {
				baseDate.addingTimeInterval(Double(dateCounter.withLock { counter in
					defer { counter += 1 }
					return counter
				}))
			}
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let session = StreamSession(
				connectionID: .videoDevice(id: "video", audioID: "audio"),
				frameSource: mockSource,
				activeItem: "TestItem",
				videoEncodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				audioEncodingConfig: AudioEncodingConfig(),
				recordingOutputMode: .combinedAudioVideo,
				recordingDirectory: localTempDir,
			)

			await session.start()
			for frameNumber in 0 ..< 5 {
				mockSource.send(.video(TestVideoFrame(
					presentationTime: CMTime(value: CMTimeValue(frameNumber), timescale: 30),
					resolution: CGSize(width: 320, height: 180),
				)))
			}
			while await session.pendingCombinedFrameCounts.video < 5 {
				await Task.yield()
			}

			await session.chop()

			for frameNumber in 30 ..< 40 {
				mockSource.send(.audio(TestAudioFrame(
					presentationTime: CMTime(value: CMTimeValue(frameNumber * 1600), timescale: 48000),
				)))
				mockSource.send(.video(TestVideoFrame(
					presentationTime: CMTime(value: CMTimeValue(frameNumber), timescale: 30),
					resolution: CGSize(width: 320, height: 180),
				)))
			}
			_ = await session.infoPublisher.first {
				$0.audioState == .recording &&
					$0.videoState == .recording &&
					($0.videoInfo?.lastTime ?? .zero) >= CMTime(value: 40, timescale: 30)
			}
			await session.stop()
		}

		let movFiles = try findAllOutputFiles(in: localTempDir, extension: "mov")
		#expect(movFiles.count == 2)
		var videoOnlyFrameCount: Int?
		var combinedFileCount = 0
		let validator = FFprobeValidator()
		for movFile in movFiles {
			let result = try await validator.probe(movFile)
			if result.streams.contains(where: { $0.codecType == "audio" }) {
				combinedFileCount += 1
			} else {
				videoOnlyFrameCount = result.streams.first { $0.codecType == "video" }?.frameCount
			}
			#expect(try await validator.validateIntegrity(movFile))
		}
		#expect(videoOnlyFrameCount == 5)
		#expect(combinedFileCount == 1)
	}

	@Test
	func combinedRecordingRecoversAfterVideoOnlyFallback() async throws {
		let mockSource = MockFrameSource(hasAudio: true, hasVideo: true)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)
		let dateCounter = Mutex<Int>(0)
		let baseDate = Date(timeIntervalSince1970: 1_000_000)

		await withDependencies {
			$0.date = DateGenerator {
				let offset = dateCounter.withLock { value -> Int in
					defer { value += 1 }
					return value
				}
				return baseDate.addingTimeInterval(Double(offset))
			}
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let session = StreamSession(
				connectionID: .videoDevice(id: "video", audioID: "audio"),
				frameSource: mockSource,
				activeItem: "TestItem",
				videoEncodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				audioEncodingConfig: AudioEncodingConfig(format: .aac(bitrate: 128_000)),
				recordingOutputMode: .combinedAudioVideo,
				recordingDirectory: localTempDir,
			)

			await session.start()

			for frameNumber in 0 ..< 30 {
				mockSource.send(.video(TestVideoFrame(
					presentationTime: CMTime(value: CMTimeValue(frameNumber), timescale: 30),
					resolution: CGSize(width: 320, height: 180),
				)))
			}
			_ = await session.infoPublisher.first {
				$0.audioState == .failed &&
					$0.videoState == .recording &&
					($0.videoInfo?.lastTime ?? .zero) >= CMTime(value: 30, timescale: 30)
			}

			for frameNumber in 0 ..< 30 {
				mockSource.send(.audio(TestAudioFrame(
					presentationTime: CMTime(value: CMTimeValue(48000 + frameNumber * 960), timescale: 48000),
				)))
				mockSource.send(.video(TestVideoFrame(
					presentationTime: CMTime(value: CMTimeValue(30 + frameNumber), timescale: 30),
					resolution: CGSize(width: 320, height: 180),
				)))
			}

			let info = await session.infoPublisher.first {
				$0.audioState == .recording &&
					$0.videoState == .recording &&
					($0.videoInfo?.lastTime ?? .zero) >= CMTime(value: 60, timescale: 30)
			}
			#expect(info?.wasInterrupted == true)
			await session.stop()
		}

		let movFiles = try findAllOutputFiles(in: localTempDir, extension: "mov")
		#expect(movFiles.count == 2)

		let validator = FFprobeValidator()
		var videoOnlyCount = 0
		var combinedCount = 0
		for movFile in movFiles {
			let result = try await validator.probe(movFile)
			let hasVideo = result.streams.contains { $0.codecType == "video" }
			let hasAudio = result.streams.contains { $0.codecType == "audio" }
			if hasVideo, hasAudio {
				combinedCount += 1
			} else if hasVideo {
				videoOnlyCount += 1
			}
			#expect(try await validator.validateIntegrity(movFile))
		}
		#expect(videoOnlyCount == 1)
		#expect(combinedCount == 1)
	}

	@Test
	func sourceSilenceMarksMissingTracksAndRecovers() async throws {
		let mockSource = MockFrameSource(hasAudio: true, hasVideo: true)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)
		let clock = TestClock()

		await withDependencies {
			$0.continuousClock = clock
			$0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let session = StreamSession(
				connectionID: .videoDevice(id: "video", audioID: "audio"),
				frameSource: mockSource,
				activeItem: "TestItem",
				videoEncodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				audioEncodingConfig: AudioEncodingConfig(),
				recordingDirectory: localTempDir,
			)

			await session.start()
			await Task.megaYield()

			mockSource.send(.video(TestVideoFrame(
				presentationTime: CMTime(value: 30, timescale: 30),
				resolution: CGSize(width: 16, height: 16),
			)))
			_ = await session.infoPublisher.first { $0.videoState == .recording }

			await clock.advance(by: StreamSession.sourceHealthCheckInterval)

			let partialInfo = await session.infoPublisher.first {
				$0.audioState == .failed && $0.videoState == .recording
			}
			#expect(partialInfo?.wasInterrupted == true)

			mockSource.send(.audio(TestAudioFrame(
				presentationTime: CMTime(value: 48000, timescale: 48000),
			)))
			let recoveredInfo = await session.infoPublisher.first {
				$0.audioState == .recording && $0.videoState == .recording
			}
			#expect(recoveredInfo?.wasInterrupted == true)

			await session.stop()
		}
	}

	@Test
	func videoAndAudioTogether() async throws {
		let mockSource = MockFrameSource(hasAudio: true, hasVideo: true)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)

		$configuration.withLock { $0.recordingDirectory = localTempDir }

		await withDependencies {
			$0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let session = StreamSession(
				connectionID: .videoDevice(id: "video", audioID: "audio"),
				frameSource: mockSource,
				activeItem: "TestItem",
				videoEncodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				audioEncodingConfig: AudioEncodingConfig(format: .aac(bitrate: 128_000)),
			)

			await session.start()

			// Send video and audio frames starting at 1 second
			for i in 0 ..< 30 {
				let videoTime = CMTime(value: CMTimeValue(30 + i), timescale: 30)
				mockSource.send(.video(TestVideoFrame(presentationTime: videoTime)))

				// Send audio every ~20ms
				let audioTime = CMTime(value: CMTimeValue(48000 + i * 960), timescale: 48000)
				mockSource.send(.audio(TestAudioFrame(presentationTime: audioTime)))
			}

			// Wait for encoding to complete
			_ = await session.infoPublisher
				.compactMap { $0.videoInfo?.lastTime }
				.first(where: { $0 >= CMTime(value: 59, timescale: 30) })
			_ = await session.infoPublisher
				.compactMap { $0.audioInfo?.lastTime }
				.first(where: { $0 >= CMTime(value: 75840, timescale: 48000) })

			await session.stop()
		}

		// Find and validate both output files
		let movFile = try findOutputFile(in: localTempDir, extension: "mov")
		let m4aFile = try findOutputFile(in: localTempDir, extension: "m4a")

		let validator = FFprobeValidator()

		let videoResult = try await validator.probe(movFile)
		#expect(videoResult.streams.first?.codecName == "h264")
		#expect(videoResult.formatName.contains("mov"))
		#expect(try await validator.validateIntegrity(movFile))

		let audioResult = try await validator.probe(m4aFile)
		#expect(audioResult.streams.first?.codecName == "aac")
		#expect(try await validator.validateIntegrity(m4aFile))
	}

	@Test
	func combinedVideoAndAudioUsesSingleMovieFile() async throws {
		let mockSource = MockFrameSource(hasAudio: true, hasVideo: true)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)

		$configuration.withLock { $0.recordingDirectory = localTempDir }

		await withDependencies {
			$0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let inputSampleRate = 96000
			let samplesPerFrame = inputSampleRate / 50
			let session = StreamSession(
				connectionID: .videoDevice(id: "video", audioID: "audio"),
				frameSource: mockSource,
				activeItem: "TestItem",
				videoEncodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				audioEncodingConfig: AudioEncodingConfig(format: .aac(bitrate: 128_000)),
				recordingOutputMode: .combinedAudioVideo,
			)

			await session.start()

			// Audio intentionally arrives before video so the combined writer has to hold
			// boundary samples until both asset-writer inputs can be configured.
			for i in 0 ..< 30 {
				let audioTime = CMTime(
					value: CMTimeValue(inputSampleRate + i * samplesPerFrame),
					timescale: CMTimeScale(inputSampleRate),
				)
				mockSource.send(.audio(TestAudioFrame(
					presentationTime: audioTime,
					sampleRate: inputSampleRate,
				)))

				let videoTime = CMTime(value: CMTimeValue(30 + i), timescale: 30)
				mockSource.send(.video(TestVideoFrame(presentationTime: videoTime)))
			}

			_ = await session.infoPublisher
				.compactMap { $0.videoInfo?.lastTime }
				.first(where: { $0 >= CMTime(value: 59, timescale: 30) })
			_ = await session.infoPublisher
				.compactMap { $0.audioInfo?.lastTime }
				.first(where: {
					$0 >= CMTime(
						value: CMTimeValue(inputSampleRate + 29 * samplesPerFrame),
						timescale: CMTimeScale(inputSampleRate),
					)
				})

			await session.stop()
		}

		let movFiles = try findAllOutputFiles(in: localTempDir, extension: "mov")
		let m4aFiles = try findAllOutputFiles(in: localTempDir, extension: "m4a")
		#expect(movFiles.count == 1)
		#expect(m4aFiles.isEmpty)

		let validator = FFprobeValidator()
		let result = try await validator.probe(#require(movFiles.first))
		#expect(result.streams.contains { $0.codecType == "video" && $0.codecName == "h264" })
		#expect(result.streams.contains {
			$0.codecType == "audio" && $0.codecName == "aac" && $0.sampleRate == 48000
		})
		#expect(try await validator.validateIntegrity(#require(movFiles.first)))
	}

	@Test
	func combinedRecordingBuffersFramesDuringWriterRetry() async throws {
		let mockSource = MockFrameSource(hasAudio: true, hasVideo: true)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)
		let recordingDirectory = localTempDir.appendingPathComponent("blocked")
		#expect(FileManager.default.createFile(atPath: recordingDirectory.path, contents: Data()))

		let clock = TestClock()
		let writerAttemptDateReads = Mutex(0)
		try await withDependencies {
			$0.continuousClock = clock
			$0.date = DateGenerator {
				writerAttemptDateReads.withLock { $0 += 1 }
				return Date(timeIntervalSince1970: 1_000_000)
			}
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let session = StreamSession(
				connectionID: .videoDevice(id: "video", audioID: "audio"),
				frameSource: mockSource,
				activeItem: "TestItem",
				videoEncodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				audioEncodingConfig: AudioEncodingConfig(format: .aac(bitrate: 128_000)),
				recordingOutputMode: .combinedAudioVideo,
				recordingDirectory: recordingDirectory,
			)
			let failedInfoTask = Task {
				await session.infoPublisher.first {
					$0.audioState == .failed && $0.videoState == .failed
				}
			}

			await session.start()
			mockSource.send(.audio(TestAudioFrame(
				presentationTime: CMTime(value: 48000, timescale: 48000),
			)))
			mockSource.send(.video(TestVideoFrame(
				presentationTime: CMTime(value: 30, timescale: 30),
			)))

			while writerAttemptDateReads.withLock({ $0 }) == 0 {
				await Task.yield()
			}

			let failedInfo = await failedInfoTask.value
			#expect(failedInfo?.wasInterrupted == true)
			let dateReadsAfterFailure = writerAttemptDateReads.withLock { $0 }

			for i in 0 ..< 10 {
				mockSource.send(.audio(TestAudioFrame(
					presentationTime: CMTime(value: CMTimeValue(96000 + i * 960), timescale: 48000),
				)))
				mockSource.send(.video(TestVideoFrame(
					presentationTime: CMTime(value: CMTimeValue(60 + i), timescale: 30),
				)))
			}
			await Task.megaYield()
			#expect(writerAttemptDateReads.withLock { $0 } == dateReadsAfterFailure)

			try FileManager.default.removeItem(at: recordingDirectory)
			try FileManager.default.createDirectory(
				at: recordingDirectory,
				withIntermediateDirectories: true,
			)
			await Task.megaYield()
			await clock.advance(by: StreamSession.writerRetryDelay)
			await Task.megaYield()

			for i in 0 ..< 30 {
				let audioTime = CMTime(value: CMTimeValue(480_000 + i * 960), timescale: 48000)
				mockSource.send(.audio(TestAudioFrame(presentationTime: audioTime)))

				let videoTime = CMTime(value: CMTimeValue(300 + i), timescale: 30)
				mockSource.send(.video(TestVideoFrame(presentationTime: videoTime)))
			}

			let recoveredInfo = await session.infoPublisher
				.compactMap { $0.videoInfo?.lastTime }
				.first(where: { $0 >= CMTime(value: 329, timescale: 30) })
			#expect(recoveredInfo != nil)

			let health = await session.infoPublisher.first {
				$0.audioState == .recording && $0.videoState == .recording
			}
			#expect(health?.wasInterrupted == true)
			#expect(writerAttemptDateReads.withLock { $0 } > dateReadsAfterFailure)

			await session.stop()
		}

		let movFile = try findOutputFile(in: recordingDirectory, extension: "mov")
		let result = try await FFprobeValidator().probe(movFile)
		let videoFrameCount = result.streams.first { $0.codecType == "video" }?.frameCount
		#expect(videoFrameCount == 40)
		#expect(try await FFprobeValidator().validateIntegrity(movFile))
	}

	@Test
	func combinedChopBuffersLeadingAudioIntoNewMovieFile() async throws {
		let mockSource = MockFrameSource(hasAudio: true, hasVideo: true)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)

		$configuration.withLock { $0.recordingDirectory = localTempDir }

		let dateCounter = Mutex<Int>(0)
		let baseDate = Date(timeIntervalSince1970: 1_000_000)

		await withDependencies {
			$0.date = DateGenerator {
				let offset = dateCounter.withLock { value -> Int in
					let current = value
					value += 1
					return current
				}
				return baseDate.addingTimeInterval(Double(offset))
			}
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let session = StreamSession(
				connectionID: .ndi(name: "Test"),
				frameSource: mockSource,
				activeItem: "TestItem",
				videoEncodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				audioEncodingConfig: AudioEncodingConfig(format: .aac(bitrate: 128_000)),
				recordingOutputMode: .combinedAudioVideo,
			)

			await session.start()

			for i in 0 ..< 15 {
				let videoTime = CMTime(value: CMTimeValue(30 + i), timescale: 30)
				mockSource.send(.video(TestVideoFrame(presentationTime: videoTime)))

				let audioTime = CMTime(value: CMTimeValue(48000 + i * 960), timescale: 48000)
				mockSource.send(.audio(TestAudioFrame(presentationTime: audioTime)))
			}

			await Task.megaYield()

			await session.chop()

			for i in 15 ..< 30 {
				let audioTime = CMTime(value: CMTimeValue(48000 + i * 960), timescale: 48000)
				mockSource.send(.audio(TestAudioFrame(presentationTime: audioTime)))

				let videoTime = CMTime(value: CMTimeValue(30 + i), timescale: 30)
				mockSource.send(.video(TestVideoFrame(presentationTime: videoTime)))
			}

			await Task.megaYield()

			await session.stop()
		}

		let movFiles = try findAllOutputFiles(in: localTempDir, extension: "mov")
		let m4aFiles = try findAllOutputFiles(in: localTempDir, extension: "m4a")
		#expect(movFiles.count == 2)
		#expect(m4aFiles.isEmpty)

		let validator = FFprobeValidator()
		for file in movFiles {
			let result = try await validator.probe(file)
			#expect(result.streams.contains { $0.codecType == "video" && $0.codecName == "h264" })
			#expect(result.streams.contains { $0.codecType == "audio" && $0.codecName == "aac" })
			#expect(try await validator.validateIntegrity(file))
		}
	}

	@Test
	func combinedAudioAllowsOverlappingBufferDurations() async throws {
		let mockSource = MockFrameSource(hasAudio: true, hasVideo: true)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)

		$configuration.withLock { $0.recordingDirectory = localTempDir }

		await withDependencies {
			$0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let session = StreamSession(
				connectionID: .ndi(name: "Test"),
				frameSource: mockSource,
				activeItem: "TestItem",
				videoEncodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				audioEncodingConfig: AudioEncodingConfig(format: .aac(bitrate: 128_000)),
				recordingOutputMode: .combinedAudioVideo,
			)

			await session.start()

			for i in 0 ..< 30 {
				let audioTime = CMTime(value: CMTimeValue(48000 + i * 480), timescale: 48000)
				mockSource.send(.audio(TestAudioFrame(presentationTime: audioTime, durationMs: 20)))

				let videoTime = CMTime(value: CMTimeValue(30 + i), timescale: 30)
				mockSource.send(.video(TestVideoFrame(presentationTime: videoTime)))
			}

			_ = await session.infoPublisher
				.compactMap { $0.audioInfo?.lastTime }
				.first(where: { $0 >= CMTime(value: 62880, timescale: 48000) })

			await session.stop()
		}

		let movFile = try findOutputFile(in: localTempDir, extension: "mov")
		let result = try await FFprobeValidator().probe(movFile)

		#expect(result.streams.contains { $0.codecType == "audio" && $0.codecName == "aac" })
		#expect(try await FFprobeValidator().validateIntegrity(movFile))
	}

	@Test
	func combinedAudioSkipsDuplicatePendingPresentationTimes() async throws {
		let mockSource = MockFrameSource(hasAudio: true, hasVideo: true)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)

		$configuration.withLock { $0.recordingDirectory = localTempDir }

		await withDependencies {
			$0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let session = StreamSession(
				connectionID: .ndi(name: "Test"),
				frameSource: mockSource,
				activeItem: "TestItem",
				videoEncodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				audioEncodingConfig: AudioEncodingConfig(format: .aac(bitrate: 128_000)),
				recordingOutputMode: .combinedAudioVideo,
			)

			await session.start()

			mockSource.send(.audio(TestAudioFrame(presentationTime: CMTime(value: 48000, timescale: 48000))))
			mockSource.send(.audio(TestAudioFrame(presentationTime: CMTime(value: 48000, timescale: 48000))))
			mockSource.send(.audio(TestAudioFrame(presentationTime: CMTime(value: 48960, timescale: 48000))))

			for i in 0 ..< 2 {
				let videoTime = CMTime(value: CMTimeValue(30 + i), timescale: 30)
				mockSource.send(.video(TestVideoFrame(presentationTime: videoTime)))
			}

			_ = await session.infoPublisher
				.compactMap { $0.audioInfo?.lastTime }
				.first(where: { $0 >= CMTime(value: 49920, timescale: 48000) })

			await session.stop()
		}

		let movFile = try findOutputFile(in: localTempDir, extension: "mov")
		let result = try await FFprobeValidator().probe(movFile)

		#expect(result.streams.contains { $0.codecType == "audio" && $0.codecName == "aac" })
		#expect(try await FFprobeValidator().validateIntegrity(movFile))
	}

	@Test
	func separateAudioSkipsDuplicatePresentationTimes() async throws {
		let mockSource = MockFrameSource(hasAudio: true, hasVideo: false)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)

		$configuration.withLock { $0.recordingDirectory = localTempDir }

		await withDependencies {
			$0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let session = StreamSession(
				connectionID: .ndi(name: "Test"),
				frameSource: mockSource,
				activeItem: "TestItem",
				videoEncodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				audioEncodingConfig: AudioEncodingConfig(format: .aac(bitrate: 128_000)),
			)

			await session.start()

			mockSource.send(.audio(TestAudioFrame(presentationTime: CMTime(value: 48000, timescale: 48000))))
			mockSource.send(.audio(TestAudioFrame(presentationTime: CMTime(value: 48000, timescale: 48000))))
			mockSource.send(.audio(TestAudioFrame(presentationTime: CMTime(value: 48960, timescale: 48000))))

			_ = await session.infoPublisher
				.compactMap { $0.audioInfo?.lastTime }
				.first(where: { $0 >= CMTime(value: 49920, timescale: 48000) })

			await session.stop()
		}

		let m4aFile = try findOutputFile(in: localTempDir, extension: "m4a")
		let result = try await FFprobeValidator().probe(m4aFile)

		#expect(result.streams.contains { $0.codecType == "audio" && $0.codecName == "aac" })
		#expect(try await FFprobeValidator().validateIntegrity(m4aFile))
	}

	@Test
	func combinedVideoAllowsOverlappingFrameDurations() async throws {
		let mockSource = MockFrameSource(hasAudio: true, hasVideo: true)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)

		$configuration.withLock { $0.recordingDirectory = localTempDir }

		await withDependencies {
			$0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let session = StreamSession(
				connectionID: .ndi(name: "Test"),
				frameSource: mockSource,
				activeItem: "TestItem",
				videoEncodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				audioEncodingConfig: AudioEncodingConfig(format: .aac(bitrate: 128_000)),
				recordingOutputMode: .combinedAudioVideo,
			)

			await session.start()

			for i in 0 ..< 30 {
				let audioTime = CMTime(value: CMTimeValue(48000 + i * 960), timescale: 48000)
				mockSource.send(.audio(TestAudioFrame(presentationTime: audioTime)))

				let videoTime = CMTime(value: CMTimeValue(30 + i), timescale: 30)
				mockSource.send(.video(TestVideoFrame(
					presentationTime: videoTime,
					duration: CMTime(value: 1, timescale: 20),
				)))
			}

			_ = await session.infoPublisher
				.compactMap { $0.videoInfo?.lastTime }
				.first(where: { $0 >= CMTime(value: 59, timescale: 30) })

			await session.stop()
		}

		let movFile = try findOutputFile(in: localTempDir, extension: "mov")
		let result = try await FFprobeValidator().probe(movFile)
		let videoStream = try #require(result.streams.first { $0.codecType == "video" })

		#expect(videoStream.frameCount == 30)
		#expect(try await FFprobeValidator().validateIntegrity(movFile))
	}

	@Test
	func chopCreatesNewFiles() async throws {
		let mockSource = MockFrameSource(hasAudio: false, hasVideo: true)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)

		$configuration.withLock { $0.recordingDirectory = localTempDir }

		// Use incrementing date generator for chop test so files have different names
		let dateCounter = Mutex<Int>(0)
		let baseDate = Date(timeIntervalSince1970: 1_000_000)

		await withDependencies {
			$0.date = DateGenerator {
				let offset = dateCounter.withLock { value -> Int in
					let current = value
					value += 1
					return current
				}
				return baseDate.addingTimeInterval(Double(offset))
			}
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let session = StreamSession(
				connectionID: .ndi(name: "Test"),
				frameSource: mockSource,
				activeItem: "TestItem",
				videoEncodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				audioEncodingConfig: AudioEncodingConfig(),
			)

			await session.start()

			// Send first batch of frames
			for i in 0 ..< 15 {
				let time = CMTime(value: CMTimeValue(30 + i), timescale: 30)
				mockSource.send(.video(TestVideoFrame(presentationTime: time)))
			}

			_ = await session.infoPublisher
				.compactMap { $0.videoInfo?.lastTime }
				.first(where: { $0 >= CMTime(value: 44, timescale: 30) })

			// Chop to create a new file
			await session.chop()

			// Send second batch of frames
			for i in 15 ..< 30 {
				let time = CMTime(value: CMTimeValue(30 + i), timescale: 30)
				mockSource.send(.video(TestVideoFrame(presentationTime: time)))
			}

			_ = await session.infoPublisher
				.compactMap { $0.videoInfo?.lastTime }
				.first(where: { $0 >= CMTime(value: 59, timescale: 30) })

			await session.stop()
		}

		// Find all .mov files - should have 2
		let movFiles = try findAllOutputFiles(in: localTempDir, extension: "mov")
		#expect(movFiles.count == 2)

		// Both files should be valid
		let validator = FFprobeValidator()
		for file in movFiles {
			#expect(try await validator.validateIntegrity(file))
		}
	}

	@Test
	func playlistItemIdentityControlsAutomaticChopping() async throws {
		let mockSource = MockFrameSource(hasAudio: false, hasVideo: true)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)

		let firstItemID = UUID()
		let dateCounter = Mutex<Int>(0)
		let baseDate = Date(timeIntervalSince1970: 1_000_000)

		await withDependencies {
			$0.date = DateGenerator {
				let offset = dateCounter.withLock { value -> Int in
					defer { value += 1 }
					return value
				}
				return baseDate.addingTimeInterval(Double(offset))
			}
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let videoConfig = VideoEncodingConfig(codec: .h264, quality: .constantMedium)
			let audioConfig = AudioEncodingConfig()
			let session = StreamSession(
				connectionID: .ndi(name: "Test"),
				frameSource: mockSource,
				activeItem: "Repeated Name",
				videoEncodingConfig: videoConfig,
				audioEncodingConfig: audioConfig,
				recordingDirectory: localTempDir,
				activeItemID: firstItemID,
			)

			await session.start()

			for index in 0 ..< 10 {
				mockSource.send(.video(TestVideoFrame(
					presentationTime: CMTime(value: CMTimeValue(30 + index), timescale: 30),
					resolution: CGSize(width: 320, height: 180),
				)))
			}
			_ = await session.infoPublisher
				.compactMap { $0.videoInfo?.lastTime }
				.first(where: { $0 >= CMTime(value: 39, timescale: 30) })

			await session.update(
				activeItem: "Renamed Label",
				videoEncodingConfig: videoConfig,
				audioEncodingConfig: audioConfig,
				recordingOutputMode: .separateFiles,
				recordingDirectory: localTempDir,
				activeItemID: firstItemID,
			)

			for index in 10 ..< 20 {
				mockSource.send(.video(TestVideoFrame(
					presentationTime: CMTime(value: CMTimeValue(30 + index), timescale: 30),
					resolution: CGSize(width: 320, height: 180),
				)))
			}
			_ = await session.infoPublisher
				.compactMap { $0.videoInfo?.lastTime }
				.first(where: { $0 >= CMTime(value: 49, timescale: 30) })

			await session.update(
				activeItem: "Renamed Label",
				videoEncodingConfig: videoConfig,
				audioEncodingConfig: audioConfig,
				recordingOutputMode: .separateFiles,
				recordingDirectory: localTempDir,
				activeItemID: UUID(),
			)

			for index in 20 ..< 30 {
				mockSource.send(.video(TestVideoFrame(
					presentationTime: CMTime(value: CMTimeValue(30 + index), timescale: 30),
					resolution: CGSize(width: 320, height: 180),
				)))
			}
			_ = await session.infoPublisher
				.compactMap { $0.videoInfo?.lastTime }
				.first(where: { $0 >= CMTime(value: 59, timescale: 30) })

			await session.stop()
		}

		let movFiles = try findAllOutputFiles(in: localTempDir, extension: "mov")
		#expect(movFiles.count == 2)
		for movFile in movFiles {
			#expect(try await FFprobeValidator().validateIntegrity(movFile))
		}
	}

	@Test
	func frameCountMatchesInput() async throws {
		let mockSource = MockFrameSource(hasAudio: false, hasVideo: true)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)

		$configuration.withLock { $0.recordingDirectory = localTempDir }

		await withDependencies {
			$0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let session = StreamSession(
				connectionID: .ndi(name: "Test"),
				frameSource: mockSource,
				activeItem: "TestItem",
				videoEncodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				audioEncodingConfig: AudioEncodingConfig(),
			)

			await session.start()

			let frameCount = 60

			// Send frames starting at 1 second
			for i in 0 ..< frameCount {
				let time = CMTime(value: CMTimeValue(30 + i), timescale: 30)
				mockSource.send(.video(TestVideoFrame(presentationTime: time)))
			}

			_ = await session.infoPublisher
				.compactMap { $0.videoInfo?.lastTime }
				.first(where: { $0 >= CMTime(value: 89, timescale: 30) })

			await session.stop()
		}

		let movFile = try findOutputFile(in: localTempDir, extension: "mov")
		let result = try await FFprobeValidator().probe(movFile)

		// Allow ±5 tolerance for potential dropped frames during encoding
		let actualFrameCount = result.streams.first?.frameCount ?? 0
		#expect(abs(actualFrameCount - 60) <= 5)
	}

	@Test
	func resolutionChangeCreatesNewFile() async throws {
		let mockSource = MockFrameSource(hasAudio: false, hasVideo: true)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)

		$configuration.withLock { $0.recordingDirectory = localTempDir }

		// Use incrementing date generator so resolution change creates file with different name
		let dateCounter = Mutex<Int>(0)
		let baseDate = Date(timeIntervalSince1970: 1_000_000)

		await withDependencies {
			$0.date = DateGenerator {
				let offset = dateCounter.withLock { value -> Int in
					let current = value
					value += 1
					return current
				}
				return baseDate.addingTimeInterval(Double(offset))
			}
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let session = StreamSession(
				connectionID: .ndi(name: "Test"),
				frameSource: mockSource,
				activeItem: "TestItem",
				videoEncodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				audioEncodingConfig: AudioEncodingConfig(),
			)

			await session.start()

			// Send frames at 1920x1080
			for i in 0 ..< 15 {
				let time = CMTime(value: CMTimeValue(30 + i), timescale: 30)
				mockSource.send(.video(TestVideoFrame(
					presentationTime: time,
					resolution: CGSize(width: 1920, height: 1080),
				)))
			}

			// Wait for encoding to complete
			_ = await session.infoPublisher
				.compactMap { $0.videoInfo?.lastTime }
				.first(where: { $0 >= CMTime(value: 44, timescale: 30) })

			// Change resolution to 1280x720
			for i in 15 ..< 30 {
				let time = CMTime(value: CMTimeValue(30 + i), timescale: 30)
				mockSource.send(.video(TestVideoFrame(
					presentationTime: time,
					resolution: CGSize(width: 1280, height: 720),
				)))
			}

			// Wait for encoding to complete
			_ = await session.infoPublisher
				.compactMap { $0.videoInfo?.lastTime }
				.first(where: { $0 >= CMTime(value: 59, timescale: 30) })

			await session.stop()
		}

		// Should have 2 files due to resolution change
		let movFiles = try findAllOutputFiles(in: localTempDir, extension: "mov")
		#expect(movFiles.count == 2)

		// Verify resolutions are different
		let validator = FFprobeValidator()
		var resolutions: Set<String> = []
		for file in movFiles {
			let result = try await validator.probe(file)
			if let stream = result.streams.first,
			   let width = stream.width,
			   let height = stream.height
			{
				resolutions.insert("\(width)x\(height)")
			}
		}
		#expect(resolutions.count == 2)
		#expect(resolutions.contains("1920x1080"))
		#expect(resolutions.contains("1280x720"))
	}

	// MARK: - Helper Methods

	private func testVideoCodec(
		_ codec: VideoEncodingConfig.Codec,
		expectedCodecName: String,
		pixelFormat: OSType = kCVPixelFormatType_32BGRA,
		quality: VideoEncodingConfig.Quality = .constantMedium,
	) async throws {
		let mockSource = MockFrameSource(hasAudio: false, hasVideo: true)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)

		$configuration.withLock { $0.recordingDirectory = localTempDir }

		await withDependencies {
			$0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let session = StreamSession(
				connectionID: .ndi(name: "Test"),
				frameSource: mockSource,
				activeItem: "TestItem",
				videoEncodingConfig: VideoEncodingConfig(codec: codec, quality: quality),
				audioEncodingConfig: AudioEncodingConfig(),
			)

			await session.start()

			// Send 30 frames starting at 1 second
			for i in 0 ..< 30 {
				let time = CMTime(value: CMTimeValue(30 + i), timescale: 30)
				mockSource.send(.video(TestVideoFrame(
					presentationTime: time,
					pixelFormat: pixelFormat,
				)))
			}

			// Wait for encoding to complete
			_ = await session.infoPublisher
				.compactMap { $0.videoInfo?.lastTime }
				.first(where: { $0 >= CMTime(value: 59, timescale: 30) })

			await session.stop()
		}

		let movFile = try findOutputFile(in: localTempDir, extension: "mov")
		let result = try await FFprobeValidator().probe(movFile)

		#expect(result.streams.first?.codecName == expectedCodecName)
		#expect(result.formatName.contains("mov"))
		#expect(try await FFprobeValidator().validateIntegrity(movFile))
	}

	private func testAudioFormat(
		_ format: AudioEncodingConfig.Format,
		expectedCodecName: String,
		inputSampleRate: Int = 48000,
		expectedOutputSampleRate: Int = 48000,
	) async throws {
		let mockSource = MockFrameSource(hasAudio: true, hasVideo: false)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)

		$configuration.withLock { $0.recordingDirectory = localTempDir }

		await withDependencies {
			$0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let session = StreamSession(
				connectionID: .ndi(name: "Test"),
				frameSource: mockSource,
				activeItem: "TestItem",
				videoEncodingConfig: VideoEncodingConfig(),
				audioEncodingConfig: AudioEncodingConfig(format: format),
			)

			await session.start()

			let samplesPerFrame = inputSampleRate / 50

			// Send 20 ms audio frames starting at one second.
			for i in 0 ..< 50 {
				let time = CMTime(
					value: CMTimeValue(inputSampleRate + i * samplesPerFrame),
					timescale: CMTimeScale(inputSampleRate),
				)
				mockSource.send(.audio(TestAudioFrame(
					presentationTime: time,
					sampleRate: inputSampleRate,
				)))
			}

			// Wait for encoding to complete
			_ = await session.infoPublisher
				.compactMap { $0.audioInfo?.lastTime }
				.first(where: {
					$0 >= CMTime(
						value: CMTimeValue(inputSampleRate + 49 * samplesPerFrame),
						timescale: CMTimeScale(inputSampleRate),
					)
				})

			await session.stop()
		}

		let fileExtension: String
		switch format {
		case .aac:
			fileExtension = "m4a"
		case .pcm:
			fileExtension = "wav"
		}

		let audioFile = try findOutputFile(in: localTempDir, extension: fileExtension)
		let result = try await FFprobeValidator().probe(audioFile)

		#expect(result.streams.first?.codecName == expectedCodecName)
		#expect(result.streams.first?.sampleRate == expectedOutputSampleRate)
		#expect(try await FFprobeValidator().validateIntegrity(audioFile))
	}

	private func findOutputFile(in directory: URL, extension ext: String) throws -> URL {
		let files = try findAllOutputFiles(in: directory, extension: ext)
		guard let file = files.first else {
			throw TestError.fileNotFound(extension: ext, directory: directory)
		}
		return file
	}

	private func findAllOutputFiles(in directory: URL, extension ext: String) throws -> [URL] {
		var files: [URL] = []

		if let enumerator = FileManager.default.enumerator(
			at: directory,
			includingPropertiesForKeys: [.isRegularFileKey],
			options: [.skipsHiddenFiles],
		) {
			for case let fileURL as URL in enumerator {
				if fileURL.pathExtension.lowercased() == ext.lowercased() {
					files.append(fileURL)
				}
			}
		}

		return files.sorted { $0.path < $1.path }
	}
}

enum TestError: Error {
	case fileNotFound(extension: String, directory: URL)
}

private final class ControlledBoundaryFrameSource: BufferedFrameSource, @unchecked Sendable {
	let id = ConnectionID.ndi(name: UUID().uuidString)
	let hasAudio = false
	let hasVideo = true
	let firstDeliveryStarted = TestAsyncGate()
	let firstDeliveryRelease = TestAsyncGate()
	let secondDeliveryStarted = TestAsyncGate()
	let secondDeliveryRelease = TestAsyncGate()

	private struct State {
		var onDrop: FrameSourceDropHandler?
		var boundaryIDs: [UUID] = []
		var automaticallyDeliverBoundaries = true
		var pendingDrop: FrameSourceDrop?
		var deliverySynchronizationCount = 0
		var nextSequence: UInt64 = 1
	}

	private let state = Mutex(State())
	private let stream: AsyncStream<FrameDelivery>
	private let continuation: AsyncStream<FrameDelivery>.Continuation
	private let gateFirstTwoDeliveries: Bool

	init(bufferLimit: Int, gateFirstTwoDeliveries: Bool = false) {
		(stream, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(bufferLimit))
		self.gateFirstTwoDeliveries = gateFirstTwoDeliveries
	}

	var boundaryIDs: [UUID] {
		state.withLock { $0.boundaryIDs }
	}

	var automaticallyDeliverBoundaries: Bool {
		get { state.withLock { $0.automaticallyDeliverBoundaries } }
		set { state.withLock { $0.automaticallyDeliverBoundaries = newValue } }
	}

	func frames() async -> any AsyncSequence<FrameDelivery, Never> {
		await frames(bufferingPolicy: .recording, onDrop: nil)
	}

	func frames(
		bufferingPolicy: FrameBufferingPolicy,
		onDrop: FrameSourceDropHandler?,
	) async -> any AsyncSequence<FrameDelivery, Never> {
		state.withLock { $0.onDrop = onDrop }
		return stream
	}

	func enqueueBoundary(id: UUID) async -> Bool {
		let shouldDeliver = state.withLock { state in
			state.boundaryIDs.append(id)
			return state.automaticallyDeliverBoundaries
		}
		if shouldDeliver {
			yield(.boundary(id), delayingDropCallback: false)
		}
		return true
	}

	func synchronizeFrameDelivery() async {
		guard gateFirstTwoDeliveries else { return }
		let delivery = state.withLock { state in
			state.deliverySynchronizationCount += 1
			return state.deliverySynchronizationCount
		}
		switch delivery {
		case 1:
			firstDeliveryStarted.open()
			await firstDeliveryRelease.wait()
		case 2:
			secondDeliveryStarted.open()
			await secondDeliveryRelease.wait()
		default:
			break
		}
	}

	func send(_ frame: Frame, delayingDropCallback: Bool = false) {
		yield(frame, delayingDropCallback: delayingDropCallback)
	}

	func deliverBoundary(id: UUID) {
		yield(.boundary(id), delayingDropCallback: false)
	}

	func deliverPendingDrop() {
		let (drop, handler) = state.withLock { state in
			let drop = state.pendingDrop
			state.pendingDrop = nil
			return (drop, state.onDrop)
		}
		if let drop {
			handler?(drop)
		}
	}

	private func yield(_ frame: Frame, delayingDropCallback: Bool) {
		let delivery = state.withLock { state -> FrameDelivery in
			defer { state.nextSequence += 1 }
			return FrameDelivery(sequence: state.nextSequence, frame: frame)
		}
		guard case let .dropped(droppedDelivery) = continuation.yield(delivery) else { return }
		let drop = FrameSourceDrop(
			media: droppedDelivery.frame.sourceDropMedia,
			cause: .subscriberBuffer,
			presentationTime: droppedDelivery.frame.presentationTime,
			replacementSequence: delivery.sequence,
		)
		let handler = state.withLock { state -> FrameSourceDropHandler? in
			if delayingDropCallback {
				state.pendingDrop = drop
				return nil
			}
			return state.onDrop
		}
		handler?(drop)
	}
}

private final class TestAsyncGate: Sendable {
	private let stream: AsyncStream<Void>
	private let continuation: AsyncStream<Void>.Continuation

	init() {
		(stream, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
	}

	func wait() async {
		for await _ in stream {
			return
		}
	}

	func open() {
		continuation.yield()
		continuation.finish()
	}
}

private struct MissingSampleBufferVideoFrame: VideoFrame, @unchecked Sendable {
	var presentationTime: CMTime
	var duration = CMTime(value: 1, timescale: 30)
	var resolution = CGSize(width: 320, height: 180)
	var sampleBuffer: CMSampleBuffer? { nil }
}
