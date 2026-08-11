import AVFoundation
import Foundation
import VideoToolbox

typealias AVDeviceAudioCapabilityResolver = @Sendable (String) -> Bool?

extension CodingUserInfoKey {
	static let avDeviceAudioCapabilityResolver = CodingUserInfoKey(
		rawValue: "co.davidbeck.ISORecorder.avDeviceAudioCapabilityResolver",
	)!
}

/// Represents the type of connection for a recording source
public enum ConnectionID: Codable, Equatable, Hashable, Sendable {
	/// NDI network source identified by its name
	case ndi(name: String)
	/// AVFoundation video capture device and an optional paired audio device,
	/// identified by their uniqueIDs
	case videoDevice(id: String, audioID: String? = nil)
	/// AVFoundation audio capture device identified by uniqueID
	case audioDevice(id: String)

	/// Returns the underlying identifier used to connect to the source
	public var identifier: String {
		switch self {
		case let .ndi(name): name
		case let .videoDevice(id, _): id
		case let .audioDevice(id): id
		}
	}

	var videoDeviceID: String? {
		switch self {
		case .ndi, .audioDevice:
			return nil
		case let .videoDevice(id, _):
			return id
		}
	}

	var audioDeviceID: String? {
		switch self {
		case .ndi:
			return nil
		case let .videoDevice(_, audioID):
			return audioID
		case let .audioDevice(id):
			return id
		}
	}

	var isAVDevice: Bool {
		switch self {
		case .ndi:
			return false
		case .videoDevice, .audioDevice:
			return true
		}
	}

	var hasVideo: Bool {
		videoDeviceID != nil || !isAVDevice
	}

	var hasAudio: Bool {
		audioDeviceID != nil || !isAVDevice
	}
}

/// Configuration for AVCaptureDevice format selection
public struct AVDeviceFormatConfig: Codable, Hashable, Sendable {
	/// How to select the device format
	public enum Mode: Codable, Hashable, Sendable {
		/// Automatically select the highest resolution format
		case highest
		/// Select a specific format by dimensions and frame rate
		case specific(width: Int, height: Int, frameRate: Double)
	}

	public var mode: Mode

	public init(mode: Mode = .highest) {
		self.mode = mode
	}

	/// Selects the best matching format from available formats
	public func selectFormat(from formats: [AVCaptureDevice.Format]) -> AVCaptureDevice.Format? {
		guard !formats.isEmpty else { return nil }

		switch mode {
		case .highest:
			// Select highest resolution, preferring landscape over square/portrait
			return formats.max { a, b in
				let aRes = a.formatDescription.dimensions
				let bRes = b.formatDescription.dimensions

				let aIsLandscape = aRes.width > aRes.height
				let bIsLandscape = bRes.width > bRes.height
				if aIsLandscape != bIsLandscape {
					return bIsLandscape
				}

				// Then by total pixel count
				let aPixels = Int(aRes.width) * Int(aRes.height)
				let bPixels = Int(bRes.width) * Int(bRes.height)
				if aPixels != bPixels {
					return aPixels < bPixels
				}

				// Then by frame rate
				let aFrameRate = a.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
				let bFrameRate = b.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
				return aFrameRate < bFrameRate
			}

		case let .specific(width, height, frameRate):
			// Find exact match or closest match
			return formats.min { a, b in
				let aRes = a.formatDescription.dimensions
				let bRes = b.formatDescription.dimensions

				let aResolutionDifference = abs(Int(aRes.width) - width) + abs(Int(aRes.height) - height)
				let bResolutionDifference = abs(Int(bRes.width) - width) + abs(Int(bRes.height) - height)
				if aResolutionDifference != bResolutionDifference {
					return aResolutionDifference < bResolutionDifference
				}

				let aRanges = a.videoSupportedFrameRateRanges.map { $0.minFrameRate ... $0.maxFrameRate }
				let bRanges = b.videoSupportedFrameRateRanges.map { $0.minFrameRate ... $0.maxFrameRate }
				let aFrameRateDifference = frameRateDistance(from: frameRate, to: aRanges)
				let bFrameRateDifference = frameRateDistance(from: frameRate, to: bRanges)
				if aFrameRateDifference != bFrameRateDifference {
					return aFrameRateDifference < bFrameRateDifference
				}

				let aMaximumFrameRate = aRanges.map(\.upperBound).max() ?? 0
				let bMaximumFrameRate = bRanges.map(\.upperBound).max() ?? 0
				return aMaximumFrameRate > bMaximumFrameRate
			}
		}
	}

	func selectFrameRate(from supportedRanges: [ClosedRange<Double>]) -> Double? {
		guard let rangeIndex = selectFrameRateRangeIndex(from: supportedRanges) else { return nil }
		let range = supportedRanges[rangeIndex]

		switch mode {
		case .highest:
			return range.upperBound
		case let .specific(_, _, requestedFrameRate):
			return min(max(requestedFrameRate, range.lowerBound), range.upperBound)
		}
	}

	func selectFrameRateRangeIndex(from supportedRanges: [ClosedRange<Double>]) -> Int? {
		guard !supportedRanges.isEmpty else { return nil }

		switch mode {
		case .highest:
			return supportedRanges.indices.max {
				supportedRanges[$0].upperBound < supportedRanges[$1].upperBound
			}
		case let .specific(_, _, requestedFrameRate):
			return supportedRanges.indices.min {
				let first = min(max(requestedFrameRate, supportedRanges[$0].lowerBound), supportedRanges[$0].upperBound)
				let second = min(max(requestedFrameRate, supportedRanges[$1].lowerBound), supportedRanges[$1].upperBound)
				return abs(first - requestedFrameRate) < abs(second - requestedFrameRate)
			}
		}
	}
}

func frameRateDistance(from requestedFrameRate: Double, to supportedRanges: [ClosedRange<Double>]) -> Double {
	supportedRanges
		.map { range in
			abs(min(max(requestedFrameRate, range.lowerBound), range.upperBound) - requestedFrameRate)
		}
		.min() ?? .infinity
}

func supportedFrameRateOptions(from ranges: [ClosedRange<Double>]) -> [Double] {
	let commonFrameRates = [
		120.0,
		60_000.0 / 1_001.0,
		60.0,
		50.0,
		30_000.0 / 1_001.0,
		30.0,
		25.0,
		24_000.0 / 1_001.0,
		24.0,
	]
	var result: [Double] = []

	for candidate in ranges.map(\.upperBound) + commonFrameRates {
		guard ranges.contains(where: { $0.contains(candidate) }) else { continue }
		guard !result.contains(where: { abs($0 - candidate) < 0.01 }) else { continue }
		result.append(candidate)
	}

	return result.sorted(by: >)
}

/// A configured recording source with optional custom naming
public struct Source: Codable, Identifiable, Hashable, Sendable {
	/// Unique identifier for this source configuration (stable across renames)
	public let id: UUID

	/// The connection information for this source
	public var connectionType: ConnectionID

	/// Optional custom display name (nil uses the default source name)
	public var customName: String

	var defaultName: String

	var videoEncodingConfig: VideoEncodingConfig
	var audioEncodingConfig: AudioEncodingConfig
	var recordingOutputMode: RecordingOutputMode

	/// Format configuration for AV capture devices (ignored for NDI sources)
	var avDeviceFormatConfig: AVDeviceFormatConfig

	/// Distinguishes legacy video-device sources, which implicitly captured embedded
	/// audio, from newly configured video-only sources.
	private var avAudioSelectionConfigured: Bool

	private enum CodingKeys: String, CodingKey {
		case id
		case connectionType
		case customName
		case defaultName
		case videoEncodingConfig
		case audioEncodingConfig
		case recordingOutputMode
		case avDeviceFormatConfig
		case avAudioSelectionConfigured
	}

	public init(
		id: UUID = UUID(),
		connectionType: ConnectionID,
		customName: String = "",
		defaultName: String,
		videoCodec: AVVideoCodecType? = nil,
		videoEncodingConfig: VideoEncodingConfig = .init(),
		audioEncodingConfig: AudioEncodingConfig = .init(),
		recordingOutputMode: RecordingOutputMode = .default,
		avDeviceFormatConfig: AVDeviceFormatConfig = .init(),
	) {
		self.id = id
		self.connectionType = connectionType
		self.customName = customName
		self.defaultName = defaultName
		self.videoEncodingConfig = videoEncodingConfig
		self.audioEncodingConfig = audioEncodingConfig
		self.recordingOutputMode = recordingOutputMode
		self.avDeviceFormatConfig = avDeviceFormatConfig
		self.avAudioSelectionConfigured = true
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)

		self.id = try container.decode(UUID.self, forKey: .id)
		let decodedConnectionType = try container.decode(ConnectionID.self, forKey: .connectionType)
		let audioSelectionConfigured = try container.decodeIfPresent(
			Bool.self,
			forKey: .avAudioSelectionConfigured,
		) ?? false
		let deviceHasAudio: AVDeviceAudioCapabilityResolver
		if let resolver = decoder.userInfo[.avDeviceAudioCapabilityResolver] as? AVDeviceAudioCapabilityResolver {
			deviceHasAudio = resolver
		} else {
			deviceHasAudio = { id in
				AVCaptureDevice(uniqueID: id)?.hasMediaType(.audio)
			}
		}
		let migratedConnection = Self.migrateLegacyAVAudioSelection(
			connectionType: decodedConnectionType,
			audioSelectionConfigured: audioSelectionConfigured,
			deviceHasAudio: deviceHasAudio,
		)
		self.connectionType = migratedConnection.connectionType
		self.avAudioSelectionConfigured = migratedConnection.audioSelectionConfigured
		self.customName = try container.decode(String.self, forKey: .customName)
		self.defaultName = try container.decode(String.self, forKey: .defaultName)
		self.videoEncodingConfig = try container.decodeIfPresent(VideoEncodingConfig.self, forKey: .videoEncodingConfig) ?? .init()
		self.audioEncodingConfig = try container.decodeIfPresent(AudioEncodingConfig.self, forKey: .audioEncodingConfig) ?? .init()
		self.recordingOutputMode = try container.decodeIfPresent(RecordingOutputMode.self, forKey: .recordingOutputMode) ?? .default
		self.avDeviceFormatConfig = try container.decodeIfPresent(AVDeviceFormatConfig.self, forKey: .avDeviceFormatConfig) ?? .init()
	}

	/// Creates an NDI source configuration
	public static func ndi(_ name: String, customName: String = "") -> Source {
		Source(connectionType: .ndi(name: name), customName: customName, defaultName: name)
	}

	/// Creates a video device source configuration
	public static func videoDevice(
		_ device: AVCaptureDevice,
		audioDevice: AVCaptureDevice? = nil,
		customName: String = "",
	) -> Source {
		Source(
			connectionType: .videoDevice(
				id: device.uniqueID,
				audioID: audioDevice?.uniqueID,
			),
			customName: customName,
			defaultName: device.localizedName,
		)
	}

	/// Creates an audio device source configuration
	public static func audioDevice(_ device: AVCaptureDevice, customName: String = "") -> Source {
		Source(connectionType: .audioDevice(id: device.uniqueID), customName: customName, defaultName: device.localizedName)
	}

	mutating func updateAVDevices(videoID: String?, audioID: String?) {
		guard videoID != nil || audioID != nil else { return }
		avAudioSelectionConfigured = true

		if let videoID {
			connectionType = .videoDevice(id: videoID, audioID: audioID)
		} else if let audioID {
			connectionType = .audioDevice(id: audioID)
		}

		let preferredDeviceID = videoID ?? audioID
		if let preferredDeviceID,
		   let device = AVCaptureDevice(uniqueID: preferredDeviceID)
		{
			defaultName = device.localizedName
		}

		if !connectionType.hasVideo || !connectionType.hasAudio {
			recordingOutputMode = .separateFiles
		}
	}

	static func migrateLegacyAVAudioSelection(
		connectionType: ConnectionID,
		audioSelectionConfigured: Bool,
		deviceHasAudio: AVDeviceAudioCapabilityResolver,
	) -> (connectionType: ConnectionID, audioSelectionConfigured: Bool) {
		guard
			!audioSelectionConfigured,
			case let .videoDevice(id, audioID) = connectionType,
			audioID == nil
		else {
			return (connectionType, true)
		}

		guard let hasEmbeddedAudio = deviceHasAudio(id) else {
			return (connectionType, false)
		}

		let migratedConnectionType: ConnectionID = hasEmbeddedAudio
			? .videoDevice(id: id, audioID: id)
			: connectionType
		return (migratedConnectionType, true)
	}

	var name: String {
		if !customName.isEmpty {
			return customName
		}

		return defaultName
	}
}

public enum RecordingOutputMode: Codable, Hashable, Sendable {
	case separateFiles
	case combinedAudioVideo

	public static var `default`: Self {
		.separateFiles
	}
}

public struct VideoEncodingConfig: Codable, Hashable, Sendable {
	public enum Codec: Codable, Hashable, Sendable {
		case h264

		case hevc
		case hevcWithAlpha

		case proRes4444
		case proRes422
		case proRes422HQ
		case proRes422LT
		case proRes422Proxy
		case appleProRes4444XQ

		public static var `default`: Self {
			.h264
		}

		var isProRes: Bool {
			switch self {
			case .h264, .hevc, .hevcWithAlpha:
				return false
			case .proRes4444, .proRes422, .proRes422HQ, .proRes422LT, .proRes422Proxy, .appleProRes4444XQ:
				return true
			}
		}

		var avCodecType: AVVideoCodecType {
			switch self {
			case .h264:
				return .h264
			case .hevc:
				return .hevc
			case .hevcWithAlpha:
				return .hevcWithAlpha
			case .proRes4444:
				return .proRes4444
			case .proRes422:
				return .proRes422
			case .proRes422HQ:
				return .proRes422HQ
			case .proRes422LT:
				return .proRes422LT
			case .proRes422Proxy:
				return .proRes422Proxy
			case .appleProRes4444XQ:
				return .appleProRes4444XQ
			}
		}
	}

	var codec: Codec = .h264

	public enum Quality: Codable, Hashable, Sendable {
		case constantLow
		case constantMedium
		case constantHigh
		case lossless

		case average(bitrate: Int)

		public static var `default`: Self {
			.constantHigh
		}

		var bitrate: Int? {
			switch self {
			case .constantLow, .constantMedium, .constantHigh, .lossless:
				return nil
			case let .average(bitrate):
				return bitrate
			}
		}
	}

	var quality: Quality

	var maxKeyFrameInterval: Int?

	// future options:
	// kVTCompressionPropertyKey_ProfileLevel

	public init(codec: Codec = .default, quality: Quality = .default, maxKeyFrameInterval: Int? = nil) {
		self.codec = codec
		self.quality = quality
		self.maxKeyFrameInterval = maxKeyFrameInterval
	}
}

public struct AudioEncodingConfig: Codable, Hashable, Sendable {
	public enum Format: Codable, Hashable, Sendable {
		case aac(bitrate: Int)
		case pcm

		public static var `default`: Self {
			.aac(bitrate: 128_000)
		}
	}

	public var format: Format

	public init(
		format: Format = .default,
	) {
		self.format = format
	}
}

extension AVVideoCodecType: @retroactive Decodable {}
extension AVVideoCodecType: @retroactive Encodable {}
