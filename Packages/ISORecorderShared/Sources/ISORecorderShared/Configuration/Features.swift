import Sharing
import SwiftUI

public enum FeatureFlag: String, CaseIterable {
	case useShortKeyframeInterval
	case remoteControlServer
	case ndiAudio
	case videoPreviews
	case audioMeters
	case recordingDuration
}

public extension SharedKey where Self == AppStorageKey<Bool>.Default {
	static func feature(_ feature: FeatureFlag) -> Self {
		Self[.appStorage(feature.rawValue), default: true]
	}
}

@propertyWrapper
public struct Feature: DynamicProperty, Sendable {
	@Shared public var wrappedValue: Bool

	public init(_ featureFlag: FeatureFlag) {
		self._wrappedValue = Shared(.feature(featureFlag))
	}
	
	@MainActor
	public var projectedValue: Binding<Bool> {
		Binding($wrappedValue)
	}
}
