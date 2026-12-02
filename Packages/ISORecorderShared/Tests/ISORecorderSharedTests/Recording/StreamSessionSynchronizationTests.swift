import AudioToolbox
import AVFoundation
import CoreMedia
import CustomDump
import Dependencies
import Foundation
import Subprocess
import Testing
@testable import ISORecorderShared

@Suite(
	"Recording synchronization",
	.dependency(\.continuousClock, TestClock()),
	.dependency(\.date, .constant(Date(timeIntervalSince1970: 1000))),
	.timeLimit(.minutes(2)),
)
struct StreamSessionSynchronizationTests {
	@Test(arguments: [false, true], [AudioEncodingConfig.Format.aac(bitrate: 128_000), .pcm])
	func audioGapsContainSilence(combined: Bool, format: AudioEncodingConfig.Format) async throws {
		let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		defer { try? FileManager.default.removeItem(at: directory) }
		let start = CMTime(seconds: 10, preferredTimescale: 48000)
		let end = CMTime(seconds: 51.6, preferredTimescale: 48000)
		let inputSampleRate = combined ? 96000 : 44100
		let writer: WriterSession
		let appendAudio: (CMSampleBuffer) async throws -> Void
		if combined {
			let movie = try CombinedWriterSession(
				startTime: start, name: "Gaps", size: CGSize(width: 160, height: 90), expectedFrameRate: 30,
				videoEncodingConfig: VideoEncodingConfig(codec: .h264), sampleRate: inputSampleRate, numberOfChannels: 2,
				audioEncodingConfig: AudioEncodingConfig(format: format), recordingDirectory: directory,
			)
			try await movie.appendVideo(#require(TestVideoFrame(presentationTime: start, resolution: CGSize(width: 160, height: 90)).sampleBuffer))
			writer = movie
			appendAudio = movie.appendAudio
		} else {
			let audio = try AudioWriterSession(
				startTime: start, name: "Gaps", sampleRate: inputSampleRate, numberOfChannels: 2,
				encodingConfig: AudioEncodingConfig(format: format), recordingDirectory: directory,
			)
			writer = audio
			appendAudio = audio.appendAudio
		}
		// A late first buffer, a forty-second interruption, and silence at the end.
		for offset in [0.2, 40.3] {
			let frame = TestAudioFrame(presentationTime: start + CMTime(seconds: offset, preferredTimescale: 48000), sampleRate: inputSampleRate, durationMs: 100)
			try await appendAudio(#require(frame.sampleBuffer))
		}
		try await writer.finish(at: end)

		let asset = AVURLAsset(url: writer.outputURL)
		let duration = try await asset.load(.duration)
		#expect(abs(duration.seconds - 41.6) < 0.05)
		let audio = try await decodeAudio(writer.outputURL)
		#expect(abs(Double(audio.count / 2) / 48000 - 41.6) < 0.05)
		for interval in [0.05 ..< 0.15, 1.0 ..< 40.0, 40.5 ..< 41.5] {
			#expect(rms(audio, in: interval) < 0.002)
		}
		// Sound after the gap must still occur at its original time.
		#expect(rms(audio, in: 0.23 ..< 0.27) > 0.1)
		#expect(rms(audio, in: 40.33 ..< 40.37) > 0.1)
	}

	@Test(arguments: [RecordingOutputMode.separateFiles, .combinedAudioVideo], [false, true])
	func delayedSourcesShareStartAndChopTimes(mode: RecordingOutputMode, relativeCameraClock: Bool) async throws {
		let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		defer { try? FileManager.default.removeItem(at: directory) }
		let instant = RecordingInstant(date: Date(timeIntervalSince1970: 1000), hostTime: CMTime(seconds: 20, preferredTimescale: 600))
		let cut = RecordingInstant(date: instant.date.addingTimeInterval(30), hostTime: instant.hostTime + CMTime(seconds: 30, preferredTimescale: 600))
		let end = RecordingInstant(date: instant.date.addingTimeInterval(58), hostTime: instant.hostTime + CMTime(seconds: 58, preferredTimescale: 600))
		let connections: [ConnectionID] = [.videoDevice(id: "Fast", audioID: "Audio"), .ndi(name: "Slow")]
		for (index, connection) in connections.enumerated() {
			let sourceClock = FrameSourceClock()
			if index == 1, relativeCameraClock {
				sourceClock.observe(CMTime(seconds: 5, preferredTimescale: 600), media: .video, at: instant.hostTime)
			}
			let source = MockFrameSource(hasAudio: true, hasVideo: true, presentationTime: { sourceClock.presentationTime(forHostTime: $0) })
			let output = directory.appendingPathComponent("Source\(index)")
			let session = StreamSession(
				connectionID: connection, frameSource: source, activeItem: "Sermon",
				videoEncodingConfig: VideoEncodingConfig(codec: .h264), audioEncodingConfig: AudioEncodingConfig(),
				recordingOutputMode: mode, recordingDirectory: output,
			)
			await session.start(at: instant)
			for boundary in [instant, cut] {
				if boundary.date == cut.date {
					await session.chop(at: cut)
				}
				let sourceTime = sourceClock.presentationTime(forHostTime: boundary.hostTime) ?? boundary.presentationTime(for: connection)
				let first = sourceTime + CMTime(seconds: index == 0 ? 0 : 27, preferredTimescale: 600)
				source.send(.video(TestVideoFrame(presentationTime: first, resolution: CGSize(width: 160, height: 90), red: 220, green: 20, blue: 20)))
				source.send(.audio(TestAudioFrame(presentationTime: first)))
			}
			// Both tracks disappear before the stop command as well.
			await session.stop(at: end)

			let files = try outputFiles(in: output, extension: "mov")
			expectNoDifference(files.count, 2)
			for (file, expectedDuration) in zip(files, [30.0, 28.0]) {
				let asset = AVURLAsset(url: file)
				let duration = try await asset.load(.duration)
				#expect(abs(duration.seconds - expectedDuration) < 0.05)
				let firstTime = try await firstVideoTime(file)
				#expect(abs(firstTime) < 0.001)
				// Verify the leading interval contains a picture, rather than an empty edit.
				let generator = AVAssetImageGenerator(asset: asset)
				generator.requestedTimeToleranceBefore = .zero
				generator.requestedTimeToleranceAfter = .zero
				let image = try await generator.image(at: CMTime(seconds: 0.1, preferredTimescale: 600))
				#expect(image.image.width == 160)
			}
			if mode == .separateFiles {
				let audioFiles = try outputFiles(in: output, extension: "m4a")
				expectNoDifference(audioFiles.count, 2)
				for (file, expectedDuration) in zip(audioFiles, [30.0, 28.0]) {
					let duration = try await AVURLAsset(url: file).load(.duration)
					#expect(abs(duration.seconds - expectedDuration) < 0.05)
				}
			}
		}
		// File prefixes describe the shared command, including the source that returned late.
		let fast = try outputFiles(in: directory.appendingPathComponent("Source0"), extension: "mov")
		let slow = try outputFiles(in: directory.appendingPathComponent("Source1"), extension: "mov")
		expectNoDifference(fast.map(\.lastPathComponent), slow.map(\.lastPathComponent))
	}

	@Test(arguments: [RecordingOutputMode.separateFiles, .combinedAudioVideo], [1, 14, 16])
	func chopPreservesAudioAcrossTheCut(mode: RecordingOutputMode, packetsBeforeMarker: Int) async throws {
		let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		defer { try? FileManager.default.removeItem(at: directory) }
		let start = RecordingInstant(date: Date(timeIntervalSince1970: 1000), hostTime: CMTime(value: 480_000, timescale: 48000))
		func instant(atSample sample: Int) -> RecordingInstant {
			let offset = CMTime(value: Int64(sample), timescale: 48000)
			return RecordingInstant(date: start.date.addingTimeInterval(offset.seconds), hostTime: start.hostTime + offset)
		}
		let source = MockFrameSource(presentationTime: { $0 })
		let session = StreamSession(
			connectionID: source.id, frameSource: source, activeItem: "Reading",
			videoEncodingConfig: VideoEncodingConfig(codec: .h264), audioEncodingConfig: AudioEncodingConfig(format: .pcm),
			recordingOutputMode: mode, recordingDirectory: directory,
		)
		await session.start(at: start)
		source.send(.video(TestVideoFrame(presentationTime: start.hostTime, resolution: CGSize(width: 160, height: 90))))
		let packetSize = 960
		let warmupPackets = 50
		// In the delayed case, 11,884 pre-cut sample frames follow the marker.
		let cutSample = (warmupPackets + 1) * packetSize + 11884
		let packetCount = warmupPackets + 20
		var cut = instant(atSample: cutSample)
		if packetsBeforeMarker == 14 {
			// An operator timestamp can land exactly between two PCM samples.
			cut.hostTime = cut.hostTime - CMTime(value: 1, timescale: 96000)
		}
		var expected: [Float] = []
		for index in 0 ..< packetCount {
			if index == warmupPackets + packetsBeforeMarker {
				await session.chop(at: cut)
				source.send(.video(TestVideoFrame(presentationTime: cut.hostTime, resolution: CGSize(width: 160, height: 90))))
			}
			let frequency = Double(211 + index * 17)
			source.send(.audio(TestAudioFrame(presentationTime: instant(atSample: index * packetSize).hostTime, frequency: frequency)))
			for sample in 0 ..< packetSize {
				expected.append(Float(sin(2 * .pi * frequency * (Double(sample) / 48000)) * 0.5))
			}
		}
		await session.stop(at: instant(atSample: packetCount * packetSize))

		let files = try outputFiles(in: directory, extension: mode == .separateFiles ? "wav" : "mov")
		try #require(files.count == 2)
		let before = try await decodeAudio(files[0])
		let after = try await decodeAudio(files[1])
		#expect(before.count == cutSample * 2)
		#expect(after.count == (expected.count - cutSample) * 2)
		let joined = before + after
		try #require(joined.count == expected.count * 2)
		let tolerance: Float = 1 / 8_388_608
		#expect(expected.indices.allSatisfy { frame in
			abs(joined[2 * frame] - expected[frame]) <= tolerance &&
				abs(joined[2 * frame + 1] - expected[frame]) <= tolerance
		})
	}

	@Test(arguments: [2, 4, 8], [AudioEncodingConfig.Format.pcm, .aac(bitrate: 128_000)])
	func audioCrossingTheStartIsTrimmed(channels: Int, format: AudioEncodingConfig.Format) async throws {
		let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		defer { try? FileManager.default.removeItem(at: directory) }
		let writer = try AudioWriterSession(
			startTime: CMTime(seconds: 1.05, preferredTimescale: 48000), name: "Trim",
			sampleRate: 48000, numberOfChannels: channels, encodingConfig: AudioEncodingConfig(format: format), recordingDirectory: directory,
		)
		try await writer.appendAudio(#require(TestAudioFrame(presentationTime: CMTime(seconds: 1, preferredTimescale: 48000), numberOfChannels: channels, durationMs: 100).sampleBuffer))
		try await writer.finish(at: CMTime(seconds: 1.1, preferredTimescale: 48000))
		let samples = try await decodeAudio(writer.outputURL)
		switch format {
		case .pcm:
			expectNoDifference(samples.count / channels, 2400)
		case .aac:
			let result = try await FFprobeValidator().probe(writer.outputURL)
			#expect(result.streams.first?.channels == 2)
			#expect(result.streams.first?.codecName == "aac")
			#expect(samples.contains { abs($0) > 0.1 })
		}
	}

	@Test(arguments: [RecordingOutputMode.separateFiles, .combinedAudioVideo])
	func cachedNDIStartupFrameDoesNotLengthenRecordedAudio(mode: RecordingOutputMode) async throws {
		let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		defer { try? FileManager.default.removeItem(at: directory) }
		let instant = RecordingInstant(date: Date(timeIntervalSince1970: 1000), hostTime: CMTime(seconds: 20, preferredTimescale: 48000))
		let clock = FrameSourceClock()
		clock.observe(CMTime(seconds: 100, preferredTimescale: 48000), media: .video, at: instant.hostTime)
		// The live stream is 17 seconds ahead of the cached initial picture.
		let liveTime = CMTime(seconds: 117, preferredTimescale: 48000)
		clock.observe(liveTime, media: .audio, at: instant.hostTime)
		clock.observe(liveTime, media: .video, at: instant.hostTime)
		let source = MockFrameSource(hasAudio: true, hasVideo: true, presentationTime: { clock.presentationTime(forHostTime: $0) })
		let session = StreamSession(
			connectionID: .ndi(name: "Cached startup"), frameSource: source, activeItem: "Cached startup",
			videoEncodingConfig: VideoEncodingConfig(codec: .h264), audioEncodingConfig: AudioEncodingConfig(),
			recordingOutputMode: mode, recordingDirectory: directory,
		)
		await session.start(at: instant)
		for offset in [0, 1, 2] {
			let time = liveTime + CMTime(seconds: Double(offset), preferredTimescale: 48000)
			source.send(.video(TestVideoFrame(presentationTime: time, resolution: CGSize(width: 160, height: 90))))
			source.send(.audio(TestAudioFrame(presentationTime: time, numberOfChannels: 8)))
		}
		await session.stop(at: RecordingInstant(date: instant.date.addingTimeInterval(3), hostTime: instant.hostTime + CMTime(seconds: 3, preferredTimescale: 48000)))
		let movies = try outputFiles(in: directory, extension: "mov")
		expectNoDifference(movies.count, 1)
		let audioURL: URL
		if mode == .separateFiles {
			let audioFiles = try outputFiles(in: directory, extension: "m4a")
			expectNoDifference(audioFiles.count, 1)
			audioURL = try #require(audioFiles.first)
		} else {
			audioURL = try #require(movies.first)
		}
		let audio = try await decodeAudio(audioURL)
		#expect(abs(Double(audio.count / 2) / 48000 - 3) < 0.1)
		#expect(rms(audio, in: 0.003 ..< 0.015) > 0.1)
	}

	@Test
	func audioTimestampJitterDoesNotAccumulateSamples() async throws {
		let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		defer { try? FileManager.default.removeItem(at: directory) }
		let start = CMTime(value: 480_000, timescale: 48000)
		let writer = try AudioWriterSession(
			startTime: start, name: "Jitter", sampleRate: 48000, numberOfChannels: 2,
			encodingConfig: AudioEncodingConfig(format: .pcm), recordingDirectory: directory,
		)
		for index in 0 ..< 50 {
			// A one-sample gap followed by a one-sample overlap must not lengthen audio.
			let offset = index * 960 + (index.isMultiple(of: 2) ? 1 : 0)
			let frame = TestAudioFrame(presentationTime: start + CMTime(value: Int64(offset), timescale: 48000))
			try await writer.appendAudio(#require(frame.sampleBuffer))
		}
		try await writer.finish(at: start + CMTime(seconds: 1, preferredTimescale: 48000))
		let samples = try await decodeAudio(writer.outputURL)
		expectNoDifference(samples.count / 2, 48000)
	}

	@Test
	func bufferedFramesBeforeTheStartDoNotCreateExtraFiles() async throws {
		let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		defer { try? FileManager.default.removeItem(at: directory) }
		let source = MockFrameSource()
		let instant = RecordingInstant(date: Date(timeIntervalSince1970: 1000), hostTime: CMTime(seconds: 20, preferredTimescale: 48000))
		let session = StreamSession(
			connectionID: .videoDevice(id: "Buffered", audioID: "Audio"), frameSource: source, activeItem: "Buffered",
			videoEncodingConfig: VideoEncodingConfig(codec: .h264), audioEncodingConfig: AudioEncodingConfig(format: .pcm),
			recordingDirectory: directory,
		)
		await session.start(at: instant)
		for offset in [-0.2, -0.1, 0.02] {
			let time = instant.hostTime + CMTime(seconds: offset, preferredTimescale: 48000)
			source.send(.video(TestVideoFrame(presentationTime: time, resolution: CGSize(width: 160, height: 90))))
		}
		for offset in [-0.2, -0.01, 0.01] {
			let time = instant.hostTime + CMTime(seconds: offset, preferredTimescale: 48000)
			source.send(.audio(TestAudioFrame(presentationTime: time)))
		}
		await session.stop(at: RecordingInstant(date: instant.date.addingTimeInterval(0.05), hostTime: instant.hostTime + CMTime(seconds: 0.05, preferredTimescale: 48000)))
		try expectNoDifference(outputFiles(in: directory, extension: "mov").count, 1)
		let audioFiles = try outputFiles(in: directory, extension: "wav")
		expectNoDifference(audioFiles.count, 1)
		let audio = try #require(audioFiles.first)
		let samples = try await decodeAudio(audio)
		expectNoDifference(samples.count / 2, 2400)
	}

	@Test
	func noninterleavedAudioCanBePaddedAndTrimmed() async throws {
		let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		defer { try? FileManager.default.removeItem(at: directory) }
		let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
		let writer = try AudioWriterSession(
			startTime: CMTime(seconds: 1.05, preferredTimescale: 48000), name: "Planar",
			sampleRate: 48000, numberOfChannels: 2, encodingConfig: AudioEncodingConfig(format: .pcm), recordingDirectory: directory,
		)
		try await writer.appendAudio(CMSampleBuffer.silence(format: format.formatDescription, sampleCount: 4800, at: CMTime(seconds: 1, preferredTimescale: 48000)))
		try await writer.appendAudio(CMSampleBuffer.silence(format: format.formatDescription, sampleCount: 4800, at: CMTime(seconds: 2, preferredTimescale: 48000)))
		try await writer.finish(at: CMTime(seconds: 2.2, preferredTimescale: 48000))
		let samples = try await decodeAudio(writer.outputURL)
		expectNoDifference(samples.count / 2, 55200)
		#expect(samples.allSatisfy { $0 == 0 })
	}

	@Test(.dependency(\.date, .constant(Date(timeIntervalSince1970: 1001))))
	func timestampRestartDoesNotPadFromAnUnrelatedClock() async throws {
		let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		defer { try? FileManager.default.removeItem(at: directory) }
		let source = MockFrameSource(hasAudio: false, hasVideo: true)
		let session = StreamSession(
			connectionID: .videoDevice(id: "Restarted", audioID: nil), frameSource: source, activeItem: "Restarted",
			videoEncodingConfig: VideoEncodingConfig(codec: .h264), audioEncodingConfig: AudioEncodingConfig(), recordingDirectory: directory,
		)
		await session.start(at: RecordingInstant(date: Date(timeIntervalSince1970: 1000), hostTime: CMTime(seconds: 10, preferredTimescale: 600)))
		source.send(.video(TestVideoFrame(presentationTime: CMTime(seconds: 10, preferredTimescale: 600), resolution: CGSize(width: 160, height: 90))))
		_ = await session.infoPublisher.first { $0.videoInfo?.lastTime ?? .zero > CMTime(seconds: 10, preferredTimescale: 600) }
		source.send(.video(TestVideoFrame(presentationTime: .zero, resolution: CGSize(width: 160, height: 90))))
		await session.stop(at: RecordingInstant(date: Date(timeIntervalSince1970: 1002), hostTime: CMTime(seconds: 12, preferredTimescale: 600)))
		let files = try outputFiles(in: directory, extension: "mov")
		expectNoDifference(files.count, 2)
		let recovered = try #require(files.last)
		let duration = try await AVURLAsset(url: recovered).load(.duration)
		#expect(duration.seconds < 0.1)
	}

	private func outputFiles(in directory: URL, extension ext: String) throws -> [URL] {
		let enumerator = try #require(FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil))
		return enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension == ext }.sorted { $0.path < $1.path }
	}

	private func decodeAudio(_ url: URL) async throws -> [Float] {
		let result = try await run(
			.name("ffmpeg"),
			arguments: ["-v", "error", "-i", url.path, "-map", "0:a:0", "-ar", "48000", "-f", "f32le", "-acodec", "pcm_f32le", "-"],
			output: .data(limit: 32 * 1024 * 1024), error: .string(limit: 4096),
		)
		guard case .exited(0) = result.terminationStatus else {
			throw FFprobeValidator.Error.commandFailed(exitCode: -1, stderr: result.standardError ?? "")
		}
		return result.standardOutput.withUnsafeBytes { bytes in
			stride(from: 0, to: bytes.count, by: MemoryLayout<Float>.size).map {
				bytes.loadUnaligned(fromByteOffset: $0, as: Float.self)
			}
		}
	}

	private func firstVideoTime(_ url: URL) async throws -> Double {
		let result = try await run(
			.name("ffprobe"),
			arguments: ["-v", "error", "-select_streams", "v:0", "-read_intervals", "%+#1", "-show_packets", "-show_entries", "packet=pts_time", "-of", "json", url.path],
			output: .string(limit: 4096), error: .string(limit: 4096),
		)
		guard case .exited(0) = result.terminationStatus else {
			throw FFprobeValidator.Error.commandFailed(exitCode: -1, stderr: result.standardError ?? "")
		}
		let json = try JSONSerialization.jsonObject(with: Data((result.standardOutput ?? "").utf8)) as? [String: Any]
		let packet = try #require((json?["packets"] as? [[String: String]])?.first)
		return try #require(packet["pts_time"].flatMap(Double.init))
	}

	private func rms(_ audio: [Float], in interval: Range<Double>) -> Double {
		let start = min(audio.count, Int(interval.lowerBound * 48000) * 2)
		let end = min(audio.count, Int(interval.upperBound * 48000) * 2)
		guard end > start else { return 0 }
		return sqrt(audio[start ..< end].reduce(0.0) { $0 + Double($1 * $1) } / Double(end - start))
	}
}
