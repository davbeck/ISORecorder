import CoreMedia
import Dependencies
import Foundation
import Sharing
import Synchronization
import Testing
@testable import ISORecorderShared

@Suite("StreamSession", .serialized)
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

	// MARK: - Audio Format Tests

	@Test
	func aacAudioFormat() async throws {
		try await testAudioFormat(.aac(bitrate: 128_000), expectedCodecName: "aac")
	}

	@Test(.disabled("PCM audio requires .caf or .wav container, but AudioWriterSession uses .m4a"))
	func pcmAudioFormat() async throws {
		try await testAudioFormat(.pcm, expectedCodecName: "pcm_s24le")
	}

	// MARK: - Integration Tests

	@Test
	func videoAndAudioTogether() async throws {
		let mockSource = MockFrameSource(hasAudio: true, hasVideo: true)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)

		$configuration.withLock { $0.recordingDirectory = localTempDir }

		try await withDependencies {
			$0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
		} operation: {
			let session = StreamSession(
				connectionID: .ndi(name: "Test"),
				frameSource: mockSource,
				activeItem: "TestItem",
				videoEncodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				audioEncodingConfig: AudioEncodingConfig(format: .aac(bitrate: 128_000))
			)

			await session.start()

			// Wait for the async task to start and register its frame listener
			try await Task.sleep(for: .milliseconds(100))

			// Send video and audio frames starting at 1 second
			for i in 0 ..< 30 {
				let videoTime = CMTime(value: CMTimeValue(30 + i), timescale: 30)
				mockSource.send(.video(TestVideoFrame(presentationTime: videoTime)))

				// Send audio every ~20ms
				let audioTime = CMTime(value: CMTimeValue(48000 + i * 960), timescale: 48000)
				mockSource.send(.audio(TestAudioFrame(presentationTime: audioTime)))
			}

			// Wait for encoding to complete
			try await Task.sleep(for: .milliseconds(500))
			await session.stop()
			try await Task.sleep(for: .milliseconds(200))
		}

		// Find and validate both output files
		let movFile = try findOutputFile(in: localTempDir, extension: "mov")
		let m4aFile = try findOutputFile(in: localTempDir, extension: "m4a")

		let validator = FFprobeValidator()

		let videoResult = try validator.probe(movFile)
		#expect(videoResult.streams.first?.codecName == "h264")
		#expect(videoResult.formatName.contains("mov"))
		#expect(try validator.validateIntegrity(movFile))

		let audioResult = try validator.probe(m4aFile)
		#expect(audioResult.streams.first?.codecName == "aac")
		#expect(try validator.validateIntegrity(m4aFile))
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

		try await withDependencies {
			$0.date = DateGenerator {
				let offset = dateCounter.withLock { value -> Int in
					let current = value
					value += 1
					return current
				}
				return baseDate.addingTimeInterval(Double(offset))
			}
		} operation: {
			let session = StreamSession(
				connectionID: .ndi(name: "Test"),
				frameSource: mockSource,
				activeItem: "TestItem",
				videoEncodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				audioEncodingConfig: AudioEncodingConfig()
			)

			await session.start()

			// Wait for the async task to start and register its frame listener
			try await Task.sleep(for: .milliseconds(100))

			// Send first batch of frames
			for i in 0 ..< 15 {
				let time = CMTime(value: CMTimeValue(30 + i), timescale: 30)
				mockSource.send(.video(TestVideoFrame(presentationTime: time)))
			}

			// Wait for encoding to complete
			try await Task.sleep(for: .milliseconds(300))

			// Chop to create a new file
			await session.chop()

			// Send second batch of frames
			for i in 15 ..< 30 {
				let time = CMTime(value: CMTimeValue(30 + i), timescale: 30)
				mockSource.send(.video(TestVideoFrame(presentationTime: time)))
			}

			try await Task.sleep(for: .milliseconds(300))
			await session.stop()
			try await Task.sleep(for: .milliseconds(200))
		}

		// Find all .mov files - should have 2
		let movFiles = try findAllOutputFiles(in: localTempDir, extension: "mov")
		#expect(movFiles.count == 2)

		// Both files should be valid
		let validator = FFprobeValidator()
		for file in movFiles {
			#expect(try validator.validateIntegrity(file))
		}
	}

	@Test
	func frameCountMatchesInput() async throws {
		let mockSource = MockFrameSource(hasAudio: false, hasVideo: true)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)

		$configuration.withLock { $0.recordingDirectory = localTempDir }

		try await withDependencies {
			$0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
		} operation: {
			let session = StreamSession(
				connectionID: .ndi(name: "Test"),
				frameSource: mockSource,
				activeItem: "TestItem",
				videoEncodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				audioEncodingConfig: AudioEncodingConfig()
			)

			await session.start()

			// Wait for the async task to start and register its frame listener
			try await Task.sleep(for: .milliseconds(100))

			let frameCount = 60

			// Send frames starting at 1 second
			for i in 0 ..< frameCount {
				let time = CMTime(value: CMTimeValue(30 + i), timescale: 30)
				mockSource.send(.video(TestVideoFrame(presentationTime: time)))
			}

			// Wait for encoding to complete
			try await Task.sleep(for: .milliseconds(500))
			await session.stop()
			try await Task.sleep(for: .milliseconds(200))
		}

		let movFile = try findOutputFile(in: localTempDir, extension: "mov")
		let result = try FFprobeValidator().probe(movFile)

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

		try await withDependencies {
			$0.date = DateGenerator {
				let offset = dateCounter.withLock { value -> Int in
					let current = value
					value += 1
					return current
				}
				return baseDate.addingTimeInterval(Double(offset))
			}
		} operation: {
			let session = StreamSession(
				connectionID: .ndi(name: "Test"),
				frameSource: mockSource,
				activeItem: "TestItem",
				videoEncodingConfig: VideoEncodingConfig(codec: .h264, quality: .constantMedium),
				audioEncodingConfig: AudioEncodingConfig()
			)

			await session.start()

			// Wait for the async task to start and register its frame listener
			try await Task.sleep(for: .milliseconds(100))

			// Send frames at 1920x1080
			for i in 0 ..< 15 {
				let time = CMTime(value: CMTimeValue(30 + i), timescale: 30)
				mockSource.send(.video(TestVideoFrame(
					presentationTime: time,
					resolution: CGSize(width: 1920, height: 1080)
				)))
			}

			// Wait for encoding to complete
			try await Task.sleep(for: .milliseconds(300))

			// Change resolution to 1280x720
			for i in 15 ..< 30 {
				let time = CMTime(value: CMTimeValue(30 + i), timescale: 30)
				mockSource.send(.video(TestVideoFrame(
					presentationTime: time,
					resolution: CGSize(width: 1280, height: 720)
				)))
			}

			try await Task.sleep(for: .milliseconds(300))
			await session.stop()
			try await Task.sleep(for: .milliseconds(200))
		}

		// Should have 2 files due to resolution change
		let movFiles = try findAllOutputFiles(in: localTempDir, extension: "mov")
		#expect(movFiles.count == 2)

		// Verify resolutions are different
		let validator = FFprobeValidator()
		var resolutions: Set<String> = []
		for file in movFiles {
			let result = try validator.probe(file)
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

	private func testVideoCodec(_ codec: VideoEncodingConfig.Codec, expectedCodecName: String) async throws {
		let mockSource = MockFrameSource(hasAudio: false, hasVideo: true)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)

		$configuration.withLock { $0.recordingDirectory = localTempDir }

		try await withDependencies {
			$0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
		} operation: {
			let session = StreamSession(
				connectionID: .ndi(name: "Test"),
				frameSource: mockSource,
				activeItem: "TestItem",
				videoEncodingConfig: VideoEncodingConfig(codec: codec, quality: .constantMedium),
				audioEncodingConfig: AudioEncodingConfig()
			)

			await session.start()

			// Wait for the async task to start and register its frame listener
			try await Task.sleep(for: .milliseconds(100))

			// Send 30 frames starting at 1 second
			for i in 0 ..< 30 {
				let time = CMTime(value: CMTimeValue(30 + i), timescale: 30)
				mockSource.send(.video(TestVideoFrame(presentationTime: time)))
			}

			// Wait for encoding to complete
			try await Task.sleep(for: .milliseconds(500))
			await session.stop()
			try await Task.sleep(for: .milliseconds(200))
		}

		let movFile = try findOutputFile(in: localTempDir, extension: "mov")
		let result = try FFprobeValidator().probe(movFile)

		#expect(result.streams.first?.codecName == expectedCodecName)
		#expect(result.formatName.contains("mov"))
		#expect(try FFprobeValidator().validateIntegrity(movFile))
	}

	private func testAudioFormat(_ format: AudioEncodingConfig.Format, expectedCodecName: String) async throws {
		let mockSource = MockFrameSource(hasAudio: true, hasVideo: false)
		let localTempDir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)

		$configuration.withLock { $0.recordingDirectory = localTempDir }

		try await withDependencies {
			$0.date = .constant(Date(timeIntervalSince1970: 1_000_000))
		} operation: {
			let session = StreamSession(
				connectionID: .ndi(name: "Test"),
				frameSource: mockSource,
				activeItem: "TestItem",
				videoEncodingConfig: VideoEncodingConfig(),
				audioEncodingConfig: AudioEncodingConfig(format: format)
			)

			await session.start()

			// Wait for the async task to start and register its frame listener
			try await Task.sleep(for: .milliseconds(100))

			// Send audio frames starting at 1 second (48000 samples = 1s at 48kHz)
			for i in 0 ..< 50 {
				let time = CMTime(value: CMTimeValue(48000 + i * 960), timescale: 48000)
				mockSource.send(.audio(TestAudioFrame(presentationTime: time)))
			}

			// Wait for encoding to complete
			try await Task.sleep(for: .milliseconds(500))
			await session.stop()
			try await Task.sleep(for: .milliseconds(200))
		}

		let m4aFile = try findOutputFile(in: localTempDir, extension: "m4a")
		let result = try FFprobeValidator().probe(m4aFile)

		#expect(result.streams.first?.codecName == expectedCodecName)
		#expect(try FFprobeValidator().validateIntegrity(m4aFile))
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
			options: [.skipsHiddenFiles]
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
