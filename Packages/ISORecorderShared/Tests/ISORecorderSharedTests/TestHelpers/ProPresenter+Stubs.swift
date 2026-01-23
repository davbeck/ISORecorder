import ProPresenter

extension CaptureStatus {
	static func stub(status: Status, captureTime: String = "0:00:00", statusText: String = "Test") -> CaptureStatus {
		self.init(status: status, captureTime: captureTime, statusText: statusText)
	}
}
