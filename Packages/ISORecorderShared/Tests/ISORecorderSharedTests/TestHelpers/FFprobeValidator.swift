import Foundation

/// Result from probing a media file with ffprobe.
struct FFprobeResult {
	/// Information about a single stream in the media file.
	struct StreamInfo {
		/// The type of stream: "video" or "audio"
		let codecType: String
		/// The codec name: "h264", "hevc", "prores", "aac", "pcm_s24le", etc.
		let codecName: String
		/// Video width (nil for audio streams)
		let width: Int?
		/// Video height (nil for audio streams)
		let height: Int?
		/// Audio sample rate in Hz (nil for video streams)
		let sampleRate: Int?
		/// Number of audio channels (nil for video streams)
		let channels: Int?
		/// Number of frames in the stream (may be nil if counting was not requested)
		let frameCount: Int?
	}

	/// All streams found in the file
	let streams: [StreamInfo]
	/// The container format name (e.g., "mov,mp4,m4a,3gp,3g2,mj2")
	let formatName: String
	/// Duration in seconds
	let duration: Double?
}

/// Helper for validating media files using ffprobe and ffmpeg.
struct FFprobeValidator {
	enum Error: Swift.Error {
		case ffprobeNotFound
		case ffmpegNotFound
		case commandFailed(exitCode: Int32, stderr: String)
		case parseError(String)
	}

	/// Paths to check for ffprobe/ffmpeg executables
	private static let searchPaths = [
		"/opt/homebrew/bin", // Apple Silicon Homebrew
		"/usr/local/bin", // Intel Homebrew
		"/usr/bin",
	]

	/// Find the ffprobe executable path
	private func findFFprobe() throws -> String {
		for path in Self.searchPaths {
			let ffprobePath = "\(path)/ffprobe"
			if FileManager.default.isExecutableFile(atPath: ffprobePath) {
				return ffprobePath
			}
		}
		throw Error.ffprobeNotFound
	}

	/// Find the ffmpeg executable path
	private func findFFmpeg() throws -> String {
		for path in Self.searchPaths {
			let ffmpegPath = "\(path)/ffmpeg"
			if FileManager.default.isExecutableFile(atPath: ffmpegPath) {
				return ffmpegPath
			}
		}
		throw Error.ffmpegNotFound
	}

	/// Get file metadata via ffprobe.
	/// Runs: ffprobe -v quiet -print_format json -show_format -show_streams -count_frames <file>
	/// - Parameter url: The media file to probe
	/// - Returns: Parsed probe result with stream and format information
	func probe(_ url: URL) throws -> FFprobeResult {
		let ffprobePath = try findFFprobe()

		let process = Process()
		process.executableURL = URL(fileURLWithPath: ffprobePath)
		process.arguments = [
			"-v", "quiet",
			"-print_format", "json",
			"-show_format",
			"-show_streams",
			"-count_frames",
			url.path,
		]

		let outputPipe = Pipe()
		let errorPipe = Pipe()
		process.standardOutput = outputPipe
		process.standardError = errorPipe

		try process.run()
		process.waitUntilExit()

		let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
		let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()

		guard process.terminationStatus == 0 else {
			let stderr = String(data: errorData, encoding: .utf8) ?? ""
			throw Error.commandFailed(exitCode: process.terminationStatus, stderr: stderr)
		}

		return try parseProbeOutput(outputData)
	}

	private func parseProbeOutput(_ data: Data) throws -> FFprobeResult {
		guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
			throw Error.parseError("Invalid JSON response")
		}

		var streams: [FFprobeResult.StreamInfo] = []

		if let streamsArray = json["streams"] as? [[String: Any]] {
			for streamDict in streamsArray {
				guard let codecType = streamDict["codec_type"] as? String,
				      let codecName = streamDict["codec_name"] as? String
				else {
					continue
				}

				let width = streamDict["width"] as? Int
				let height = streamDict["height"] as? Int
				let sampleRate: Int? = (streamDict["sample_rate"] as? String).flatMap { Int($0) }
				let channels = streamDict["channels"] as? Int
				let frameCount: Int? = (streamDict["nb_read_frames"] as? String).flatMap { Int($0) }

				streams.append(FFprobeResult.StreamInfo(
					codecType: codecType,
					codecName: codecName,
					width: width,
					height: height,
					sampleRate: sampleRate,
					channels: channels,
					frameCount: frameCount,
				))
			}
		}

		let formatDict = json["format"] as? [String: Any]
		let formatName = formatDict?["format_name"] as? String ?? ""
		let duration: Double? = (formatDict?["duration"] as? String).flatMap { Double($0) }

		return FFprobeResult(streams: streams, formatName: formatName, duration: duration)
	}

	/// Validate file integrity by decoding the entire file.
	/// Runs: ffmpeg -v error -i <file> -f null -
	/// This decodes every frame to verify no corruption. Slower but catches issues that metadata-only parsing would miss.
	/// - Parameter url: The media file to validate
	/// - Returns: true if the file decodes without errors
	func validateIntegrity(_ url: URL) throws -> Bool {
		let ffmpegPath = try findFFmpeg()

		let process = Process()
		process.executableURL = URL(fileURLWithPath: ffmpegPath)
		process.arguments = [
			"-v", "error",
			"-i", url.path,
			"-f", "null",
			"-",
		]

		let outputPipe = Pipe()
		let errorPipe = Pipe()
		process.standardOutput = outputPipe
		process.standardError = errorPipe

		try process.run()
		process.waitUntilExit()

		let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
		let errorOutput = String(data: errorData, encoding: .utf8) ?? ""

		// If there's any error output, the file has issues
		// Exit code 0 with no error output means the file is valid
		return process.terminationStatus == 0 && errorOutput.isEmpty
	}
}
