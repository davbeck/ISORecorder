internal import Combine
import Dependencies
import Foundation
import Observation
import ProPresenter
import Sharing

struct ProPresenterDependency: DependencyKey {
	var getClient: @MainActor () -> ProPresenterClient?

	@MainActor
	var client: ProPresenterClient? {
		getClient()
	}

	init(
		getClient: @escaping @MainActor () -> ProPresenterClient? = unimplemented(placeholder: nil)
	) {
		self.getClient = getClient
	}

	static var liveValue: ProPresenterDependency {
		@Shared(.configuration) var configuration

		var _proPresenterClient: ProPresenterClient?
		var proPresenterClientTask: Task<Void, Never>?

		return .init(getClient: {
			if _proPresenterClient?.baseURL == configuration.proPresenter.url {
				return _proPresenterClient
			}

			guard let baseURL = configuration.proPresenter.url else {
				proPresenterClientTask?.cancel()
				proPresenterClientTask = nil
				return nil
			}

			let client = ProPresenterClient(baseURL: baseURL)
			_proPresenterClient = client

			proPresenterClientTask = Task {
				await client.watchUpdates()
			}

			return client
		})
	}

	static var testValue: ProPresenterDependency {
		return .init()
	}

	static var previewValue: ProPresenterDependency {
		return .init(getClient: { nil })
	}
}

extension DependencyValues {
	var proPresenter: ProPresenterDependency {
		get {
			self[ProPresenterDependency.self]
		}
		set {
			self[ProPresenterDependency.self] = newValue
		}
	}
}
