import CoreMedia
import Foundation

/// One recording command, expressed in the clocks used by capture devices and NDI.
struct RecordingInstant: Sendable {
	var date: Date
	var hostTime: CMTime

	static func now(date: Date) -> Self {
		Self(date: date, hostTime: CMClockGetTime(CMClockGetHostTimeClock()))
	}

	func presentationTime(for connection: ConnectionID) -> CMTime {
		if case .ndi = connection {
			return CMTime(seconds: date.timeIntervalSince1970, preferredTimescale: 10_000_000)
		}
		return hostTime
	}
}
