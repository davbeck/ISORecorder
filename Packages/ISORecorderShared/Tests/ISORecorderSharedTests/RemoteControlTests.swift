import Dependencies
import Foundation
import ISORecorderProtocol
import Testing
@testable import ISORecorderShared

@MainActor
@Suite struct RemoteControlTests {
	@Test func legacyHTTPRoutesHaveExactResponseShapes() async throws {
		let manager = RecordingManagerMock()
		let gateway = withDependencies { $0.recordingManager = manager } operation: { RecorderCommandGateway() }
		let status = await gateway.automation(method: "GET", path: "/recording/status")
		#expect(status.status == 200)
		#expect(NSDictionary(dictionary: status.json).isEqual(to: ["success": true, "isActive": false, "sources": []]))
		for _ in 0 ..< 2 {
			let start = await gateway.automation(method: "PUT", path: "/recording/start")
			#expect(start.status == 200)
			#expect(NSDictionary(dictionary: start.json).isEqual(to: ["success": true, "isActive": true]))
			#expect(manager.isActive)
		}
		for _ in 0 ..< 2 {
			let stop = await gateway.automation(method: "PUT", path: "/recording/stop")
			#expect(stop.status == 200)
			#expect(NSDictionary(dictionary: stop.json).isEqual(to: ["success": true, "isActive": false]))
			#expect(!manager.isActive)
		}
		for (method, path) in [("GET", "/recording/start"), ("POST", "/recording/stop"), ("PUT", "/recording/status"), ("GET", "/recording/status/")] {
			let missing = await gateway.automation(method: method, path: path)
			#expect(missing.status == 404)
			#expect(NSDictionary(dictionary: missing.json).isEqual(to: ["success": false, "error": "Not found"]))
		}
		#expect(await (gateway.execute(.setSectionName("Sermon"))).succeeded)
		#expect(manager.currentItemName == "Sermon")
	}

	@Test func proxyDimensionsFitAndPreserveAspectRatio() {
		let config = RemotePreviewConfiguration()
		#expect(config.dimensions(for: .init(width: 1920, height: 1080)) == .init(width: 640, height: 360))
		#expect(config.dimensions(for: .init(width: 1080, height: 1920)) == .init(width: 202, height: 360))
		#expect(config.dimensions(for: .init(width: 320, height: 180)) == .init(width: 320, height: 180))
	}
}

@Suite struct LogStoreTests {
	@Test func excludesOldEntriesWithoutRelyingOnTheCap() async throws {
		let now = Date(timeIntervalSince1970: 1_700_000_000)
		let store = LogStore(date: .init { now })
		await store.append(timestamp: now - 301, level: .info, message: "Old")
		await store.append(timestamp: now - 299, level: .info, message: "Recent")
		let stream = try await store.subscribe()
		var iterator = stream.makeAsyncIterator()
		let history = await iterator.next()
		#expect(history?.map(\.message) == ["Recent"])
	}

	@Test func historyCutoffCapAndLiveHandoff() async throws {
		let now = Date(timeIntervalSince1970: 1_700_000_000)
		let store = LogStore(date: .init { now })
		await store.append(timestamp: now - 301, level: .info, message: "Too old")
		for index in 0 ..< 501 {
			await store.append(timestamp: now, level: .info, message: "Entry \(index)")
		}
		let stream = try await store.subscribe()
		await store.append(timestamp: now, level: .warning, message: "After registration")
		var iterator = stream.makeAsyncIterator()
		let history = try #require(await iterator.next())
		#expect(history.count == 500)
		#expect(history.first?.message == "Entry 1")
		let live = try #require(await iterator.next())
		#expect(live.map(\.message) == ["After registration"])
		#expect(live[0].sequence > history.last!.sequence)
	}

	@Test func tailsDailyFileAndParsesMultilineEntries() async throws {
		let now = Date(timeIntervalSince1970: 1_700_000_000)
		let url = URL.temporaryDirectory.appending(component: UUID().uuidString)
		defer { try? FileManager.default.removeItem(at: url) }
		let text = "\((now - 301).formatted(.iso8601)) info: Old\n\((now - 60).formatted(.iso8601)) error: Failure\nMore detail\n"
		try Data(text.utf8).write(to: url)
		let store = LogStore(date: .init { now })
		let stream = try await store.subscribe(currentFile: url)
		var iterator = stream.makeAsyncIterator()
		let history = try #require(await iterator.next())
		#expect(history.count == 1)
		#expect(history.first?.message == "Failure\nMore detail")
		#expect(history.first?.level == .error)
	}
}
