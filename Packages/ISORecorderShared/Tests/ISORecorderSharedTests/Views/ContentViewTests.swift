import AppKit
import CustomDump
import Dependencies
import SwiftUI
import Testing
@testable import ISORecorderShared

@MainActor
@Suite("ContentView")
struct ContentViewTests {
	@Test
	func topBarHeightDoesNotChangeDuringRecordingTransitions() {
		let manager = RecordingManagerMock()
		let idleHeight = topBarHeight(manager: manager)

		manager.isStartingRecording = true
		let startingHeight = topBarHeight(manager: manager)

		manager.isStartingRecording = false
		manager.isStoppingRecording = true
		let stoppingHeight = topBarHeight(manager: manager)

		expectNoDifference(
			[startingHeight, stoppingHeight],
			[idleHeight, idleHeight],
		)
	}

	private func topBarHeight(manager: RecordingManagerMock) -> CGFloat {
		withDependencies {
			$0.continuousClock = ContinuousClock()
			$0.proPresenter = ProPresenterDependency(client: { nil })
			$0.recordingManager = manager
		} operation: {
			let hostingView = NSHostingView(
				rootView: ContentView()
					.topBar()
					.frame(width: 1024),
			)
			hostingView.layoutSubtreeIfNeeded()
			return hostingView.fittingSize.height
		}
	}
}
