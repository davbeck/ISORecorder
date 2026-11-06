#if os(macOS)
	import AppKit
	import Dependencies
	import DependenciesTestSupport
	import ISORecorderProtocol
	import Network
	import SnapshotTesting
	import SwiftUI
	import Testing
	@testable import ISORemoteFeature

	@MainActor
	@Suite(.snapshots, .dependencies { $0.continuousClock = TestClock() })
	struct RemoteViewSnapshotTests {
		@Test func dashboardLayouts() {
			for (width, height, dark) in [(400, 600, false), (860, 720, false), (1260, 900, true)] {
				let driver = Driver()
				let id = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
				let recorder = DiscoveredRecorder(id: id, name: "Sanctuary", endpoint: .hostPort(host: "localhost", port: 1234))
				let model = RemoteRecorderModel(driver: driver, selectedID: id)
				model.setForeground(true); driver.results?([recorder]); driver.handshake(id: id)
				var snapshot = RecorderSnapshot()
				snapshot.state = .recording
				snapshot.sectionName = "Sunday Morning Service"
				snapshot.recordingDirectory = "/Volumes/Recordings/ISO"
				snapshot.storage = .init(availableBytes: 512_000_000_000, totalBytes: 1_000_000_000_000)
				snapshot.proPresenterEndpoint = "http://propresenter.local:1025"
				snapshot.proPresenterState = "Connected"
				snapshot.sources = (0 ..< 3).map { index in
					var source = RemoteSource(id: UUID(uuidString: "22222222-2222-2222-2222-22222222222\(index)")!, name: ["Main Camera", "Wide Camera — Sanctuary Rear Balcony", "House Audio"][index])
					source.isAvailable = true; source.hasVideo = index < 2; source.hasAudio = true
					source.status = index == 1 ? .recordingInterrupted : .recording
					source.duration = 1234
					source.audio = .init(levels: [-18, -140], peaks: [-6, -140])
					return source
				}
				driver.message?(.init(.snapshot(snapshot), revision: 2))
				let size = CGSize(width: width, height: height)
				let view = RemoteFixedScaleHostingView(rootView: RemoteRecorderView(model: model).dashboard.frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, dark ? .dark : .light).environment(\.locale, Locale(identifier: "en_US")))
				view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
				view.frame = CGRect(origin: .zero, size: size)
				let window = RemoteFixedScaleWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
				window.isReleasedWhenClosed = false
				window.contentView = view
				window.orderFront(nil)
				defer { window.close() }
				RunLoop.main.run(until: Date())
				view.layoutSubtreeIfNeeded()
				window.displayIfNeeded()
				assertSnapshot(of: view, as: .image(size: size), named: "\(width)-\(dark ? "dark" : "light")")
				model.setForeground(false)
			}
		}
	}

	@MainActor
	private final class RemoteFixedScaleWindow: NSWindow {
		// Keep SwiftUI's display scale consistent with the bitmap on every desktop display.
		override var backingScaleFactor: CGFloat { 2 }
	}

	@MainActor
	private final class RemoteFixedScaleHostingView<Content: View>: NSHostingView<Content> {
		override func bitmapImageRepForCachingDisplay(in rect: NSRect) -> NSBitmapImageRep? {
			let bitmap = NSBitmapImageRep(
				bitmapDataPlanes: nil,
				pixelsWide: Int((rect.width * 2).rounded(.up)),
				pixelsHigh: Int((rect.height * 2).rounded(.up)),
				bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
				isPlanar: false, colorSpaceName: .calibratedRGB,
				bytesPerRow: 0, bitsPerPixel: 0,
			)
			bitmap?.size = rect.size
			return bitmap
		}
	}
#endif
