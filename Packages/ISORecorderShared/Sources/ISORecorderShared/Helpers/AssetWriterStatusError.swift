import AVFoundation

extension AVAssetWriter {
	func checkWritable() throws {
		let status = self.status
		switch status {
		case .unknown:
			throw AssetWriterError.invalidWriterStatus(status)
		case .cancelled:
			throw CancellationError()
		case .failed:
			throw self.error ?? AssetWriterError.invalidWriterStatus(status)
		case .completed:
			throw AssetWriterError.invalidWriterStatus(status)
		case .writing:
			return
		@unknown default:
			throw AssetWriterError.invalidWriterStatus(status)
		}
	}
}

enum AssetWriterError: Swift.Error {
	case notStarted
	case cannotAddInput(AVMediaType)
	case invalidWriterStatus(AVAssetWriter.Status)
	case appendFailed
}
