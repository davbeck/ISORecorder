import Sharing

extension SharedKey where Self == AppStorageKey<Bool>.Default {
	static var useShortKeyframeInterval: Self {
		Self[.appStorage("useShortKeyframeInterval"), default: false]
	}
}
