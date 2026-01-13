import AVFoundation
import Foundation

/// Represents the type of connection for a recording source
public enum ConnectionID: Codable, Equatable, Hashable, Sendable {
	/// NDI network source identified by its name
	case ndi(name: String)
	/// AVFoundation video capture device identified by uniqueID
	case videoDevice(id: String)
	/// AVFoundation audio capture device identified by uniqueID
	case audioDevice(id: String)

	/// Returns the underlying identifier used to connect to the source
	public var identifier: String {
		switch self {
		case let .ndi(name): name
		case let .videoDevice(id): id
		case let .audioDevice(id): id
		}
	}

	var deviceID: String? {
		switch self {
		case .ndi:
			return nil
		case let .videoDevice(id), let .audioDevice(id):
			return id
		}
	}
}

/// A configured recording source with optional custom naming
public struct Source: Codable, Identifiable, Equatable, Hashable, Sendable {
	/// Unique identifier for this source configuration (stable across renames)
	public let id: UUID

	/// The connection information for this source
	public var connectionType: ConnectionID

	/// Optional custom display name (nil uses the default source name)
	public var customName: String

	let defaultName: String

	public init(
		id: UUID = UUID(),
		connectionType: ConnectionID,
		customName: String = "",
		defaultName: String
	) {
		self.id = id
		self.connectionType = connectionType
		self.customName = customName
		self.defaultName = defaultName
	}

	/// Creates an NDI source configuration
	public static func ndi(_ name: String, customName: String = "") -> Source {
		Source(connectionType: .ndi(name: name), customName: customName, defaultName: name)
	}

	/// Creates a video device source configuration
	public static func videoDevice(_ device: AVCaptureDevice, customName: String = "") -> Source {
		Source(connectionType: .videoDevice(id: device.uniqueID), customName: customName, defaultName: device.localizedName)
	}

	/// Creates an audio device source configuration
	public static func audioDevice(_ device: AVCaptureDevice, customName: String = "") -> Source {
		Source(connectionType: .audioDevice(id: device.uniqueID), customName: customName, defaultName: device.localizedName)
	}

	var name: String {
		if !customName.isEmpty {
			return customName
		}

		return defaultName
	}
}
