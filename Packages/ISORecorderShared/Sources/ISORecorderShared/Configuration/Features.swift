import Sharing

//public extension SharedKey where Self == AppStorageKey<Bool>.Default {
//	static var useShortKeyframeInterval: Self {
//		Self[.appStorage("useShortKeyframeInterval"), default: true]
//	}
//
//	static var remoteControlServer: Self {
//		Self[.appStorage("remoteControlServer"), default: true]
//	}
//
//	static var videoPreviews: Self {
//		Self[.appStorage("videoPreviews"), default: true]
//	}
//}

public enum Feature: String, CaseIterable {
	case useShortKeyframeInterval
	case remoteControlServer
	case videoPreviews
}

public extension SharedKey where Self == AppStorageKey<Bool>.Default {
	static func feature(_ feature: Feature) -> Self {
		Self[.appStorage(feature.rawValue), default: true]
	}
}
