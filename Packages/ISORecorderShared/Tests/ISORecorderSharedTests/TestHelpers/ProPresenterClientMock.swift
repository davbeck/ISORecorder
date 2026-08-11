import Foundation
import Observation
import ProPresenter
@testable import ISORecorderShared

@Observable
@MainActor
final class ProPresenterClientMock {
	let baseURL: URL

	var captureStatus: CaptureStatus?
	var currentItemID = UUID()
	var currentItemName: String?
	var watchStatus: ISORecorderShared.ProPresenterClient.WatchStatus = .waiting

	init(baseURL: URL) {
		self.baseURL = baseURL
	}
}

extension ISORecorderShared.ProPresenterClient {
	init(_ mock: ProPresenterClientMock) {
		self.init(
			baseURL: mock.baseURL,
			watchStatus: { mock.watchStatus },
			captureStatus: { mock.captureStatus },
			currentItem: {
				mock.currentItemName.map { ProPresenterItem(id: mock.currentItemID, name: $0) }
			},
		)
	}
}
