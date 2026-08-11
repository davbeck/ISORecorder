internal import Combine
import Dependencies
import Foundation
import Observation
import ProPresenter
import Sharing

struct ProPresenterItem: Equatable, Sendable {
	var id: UUID
	var name: String
}

/// A struct wrapper around ProPresenterClient that exposes its functionality through closures
public struct ProPresenterClient: Sendable {
	typealias WatchStatus = ProPresenter.ProPresenterClient.WatchStatus

	public nonisolated static let defaultPort = ProPresenter.ProPresenterClient.defaultPort

	public nonisolated static let defaultHost = ProPresenter.ProPresenterClient.defaultHost

	var baseURL: URL

	var getWatchStatus: @MainActor @Sendable () -> ProPresenterClient.WatchStatus
	var getCaptureStatus: @MainActor @Sendable () -> CaptureStatus?
	var getCurrentItem: @MainActor @Sendable () -> ProPresenterItem?

	init(
		baseURL: URL,
		watchStatus: @escaping @MainActor @Sendable () -> WatchStatus = unimplemented("watchStatus", placeholder: .waiting),
		captureStatus: @escaping @MainActor @Sendable () -> CaptureStatus? = unimplemented("captureStatus", placeholder: nil),
		currentItem: @escaping @MainActor @Sendable () -> ProPresenterItem? = unimplemented("currentItem", placeholder: nil),
	) {
		self.baseURL = baseURL
		self.getWatchStatus = watchStatus
		self.getCaptureStatus = captureStatus
		self.getCurrentItem = currentItem
	}

	/// Creates a wrapper backed by a real ProPresenterClient
	@MainActor
	init(client: ProPresenter.ProPresenterClient) {
		self.baseURL = client.baseURL
		self.getWatchStatus = { client.watchStatus }
		self.getCaptureStatus = { client.captureStatus }
		self.getCurrentItem = {
			client.activePlaylist?.presentation?.item.map {
				ProPresenterItem(id: $0.uuid, name: $0.name)
			}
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
		currentItem?.name
	}

	@MainActor
	var currentItem: ProPresenterItem? {
		getCurrentItem()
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
		var activeSubscriptions: [ProPresenter.ProPresenterClient.StatusSubscription] = []

		return .init(client: {
			var subscriptions: [ProPresenter.ProPresenterClient.StatusSubscription] = [.activePlaylist]
			if configuration.proPresenter.startAndStopOnCapture {
				subscriptions.append(.captureStatus)
			}

			if _proPresenterClient?.baseURL == configuration.proPresenter.url,
			   activeSubscriptions == subscriptions
			{
				if let client = _proPresenterClient {
					return ProPresenterClient(client: client)
				}
				return nil
			}

			guard let baseURL = configuration.proPresenter.url else {
				proPresenterClientTask?.cancel()
				proPresenterClientTask = nil
				_proPresenterClient = nil
				activeSubscriptions = []
				return nil
			}

			proPresenterClientTask?.cancel()

			let client = ProPresenter.ProPresenterClient(baseURL: baseURL)
			_proPresenterClient = client
			activeSubscriptions = subscriptions

			proPresenterClientTask = Task {
				await client.watchUpdates(subscriptions: subscriptions)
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
