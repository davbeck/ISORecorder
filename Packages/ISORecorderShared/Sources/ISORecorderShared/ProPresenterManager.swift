internal import Combine
import Dependencies
import Foundation
import Observation
import ProPresenter
import Sharing

/// A struct wrapper around ProPresenterClient that exposes its functionality through closures
public struct ProPresenterClient: Sendable {
	typealias WatchStatus = ProPresenter.ProPresenterClient.WatchStatus

	public nonisolated static let defaultPort = ProPresenter.ProPresenterClient.defaultPort

	public nonisolated static let defaultHost = ProPresenter.ProPresenterClient.defaultHost

	var baseURL: URL

	var getWatchStatus: @MainActor @Sendable () -> ProPresenterClient.WatchStatus
	var getCaptureStatus: @MainActor @Sendable () -> CaptureStatus?
	var getCurrentItemName: @MainActor @Sendable () -> String?

	init(
		baseURL: URL,
		watchStatus: @escaping @MainActor @Sendable () -> WatchStatus = unimplemented("watchStatus", placeholder: .waiting),
		captureStatus: @escaping @MainActor @Sendable () -> CaptureStatus? = unimplemented("captureStatus", placeholder: nil),
		currentItemName: @escaping @MainActor @Sendable () -> String? = unimplemented("currentItemName", placeholder: nil),
	) {
		self.baseURL = baseURL
		self.getWatchStatus = watchStatus
		self.getCaptureStatus = captureStatus
		self.getCurrentItemName = currentItemName
	}

	/// Creates a wrapper backed by a real ProPresenterClient
	@MainActor
	init(client: ProPresenter.ProPresenterClient) {
		self.baseURL = client.baseURL
		self.getWatchStatus = { client.watchStatus }
		self.getCaptureStatus = { client.captureStatus }
		self.getCurrentItemName = {
			client.presentationCurrent?.presentation?.id.name ??
				client.activePlaylist?.presentation?.item?.name
		}
	}

	@MainActor
	var watchStatus: WatchStatus {
		getWatchStatus()
	}

	@MainActor
	var captureStatus: CaptureStatus? {
		getCaptureStatus()
	}

	@MainActor
	var currentItemName: String? {
		getCurrentItemName()
	}
}

struct ProPresenterDependency: Sendable {
	var getClient: @MainActor @Sendable () -> ProPresenterClient?

	init(
		client: @escaping @MainActor @Sendable () -> ProPresenterClient? = unimplemented("client", placeholder: nil),
	) {
		self.getClient = client
	}

	@MainActor
	var client: ProPresenterClient? {
		getClient()
	}
}

extension ProPresenterDependency: DependencyKey {
	static var liveValue: ProPresenterDependency {
		@Shared(.configuration) var configuration

		var _proPresenterClient: ProPresenter.ProPresenterClient?
		var proPresenterClientTask: Task<Void, Never>?

		return .init(client: {
			if _proPresenterClient?.baseURL == configuration.proPresenter.url {
				if let client = _proPresenterClient {
					return ProPresenterClient(client: client)
				}
				return nil
			}

			guard let baseURL = configuration.proPresenter.url else {
				proPresenterClientTask?.cancel()
				proPresenterClientTask = nil
				_proPresenterClient = nil
				return nil
			}

			proPresenterClientTask?.cancel()

			let client = ProPresenter.ProPresenterClient(baseURL: baseURL)
			_proPresenterClient = client

			proPresenterClientTask = Task {
				await client.watchUpdates()
			}

			return ProPresenterClient(client: client)
		})
	}

	static var testValue: ProPresenterDependency {
		.init()
	}

	static var previewValue: ProPresenterDependency {
		.init(client: { nil })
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
