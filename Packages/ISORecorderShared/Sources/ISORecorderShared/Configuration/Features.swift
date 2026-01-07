import Sharing

public extension SharedKey where Self == AppStorageKey<Bool>.Default {
	static var useShortKeyframeInterval: Self {
		Self[.appStorage("useShortKeyframeInterval"), default: true]
	}

	static var remoteControlServer: Self {
		Self[.appStorage("remoteControlServer"), default: true]
	}
}
