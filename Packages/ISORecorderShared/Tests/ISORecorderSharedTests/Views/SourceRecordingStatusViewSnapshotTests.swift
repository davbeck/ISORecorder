import AppKit
import Foundation
import SnapshotTesting
import SwiftUI
import Testing
@testable import ISORecorderShared

@MainActor
@Suite("SourceRecordingStatusView snapshots", .snapshots)
struct SourceRecordingStatusViewSnapshotTests {
	private static let snapshotSize = CGSize(width: 350, height: 310)

	@Test
	func visibleStatuses() {
		assertSnapshot(
			of: makeStatusMatrix(
				colorScheme: .light,
				appearanceName: .aqua,
			),
			as: .image(size: Self.snapshotSize),
			named: "light",
		)

		assertSnapshot(
			of: makeStatusMatrix(
				colorScheme: .dark,
				appearanceName: .darkAqua,
			),
			as: .image(size: Self.snapshotSize),
			named: "dark",
		)
	}

	private func makeStatusMatrix(
		colorScheme: ColorScheme,
		appearanceName: NSAppearance.Name,
	) -> NSView {
		let content = SourceRecordingStatusMatrix()
			.padding(16)
			.frame(
				width: Self.snapshotSize.width,
				height: Self.snapshotSize.height,
				alignment: .topLeading,
			)
			.background(Color(nsColor: .windowBackgroundColor))
			.environment(\.colorScheme, colorScheme)
			.environment(\.layoutDirection, .leftToRight)
			.environment(\.locale, Locale(identifier: "en_US"))

		let hostingView = FixedScaleHostingView(rootView: content)
		hostingView.appearance = NSAppearance(named: appearanceName)
		hostingView.frame = CGRect(origin: .zero, size: Self.snapshotSize)
		hostingView.layoutSubtreeIfNeeded()

		return hostingView
	}
}

@MainActor
private final class FixedScaleHostingView<Content: View>: NSHostingView<Content> {
	override func bitmapImageRepForCachingDisplay(in rect: NSRect) -> NSBitmapImageRep? {
		let scale: CGFloat = 2
		let bitmap = NSBitmapImageRep(
			bitmapDataPlanes: nil,
			pixelsWide: Int((rect.width * scale).rounded(.up)),
			pixelsHigh: Int((rect.height * scale).rounded(.up)),
			bitsPerSample: 8,
			samplesPerPixel: 4,
			hasAlpha: true,
			isPlanar: false,
			colorSpaceName: .calibratedRGB,
			bytesPerRow: 0,
			bitsPerPixel: 0,
		)

		bitmap?.size = rect.size
		return bitmap
	}
}

private struct SourceRecordingStatusMatrix: View {
	var body: some View {
		VStack(alignment: .leading, spacing: 12) {
			SourceRecordingStatusView(status: .waiting)
			SourceRecordingStatusView(status: .droppedVideoFrames)
			SourceRecordingStatusView(status: .droppedAudio)
			SourceRecordingStatusView(status: .droppedAudioAndVideo)
			SourceRecordingStatusView(status: .recordingInterrupted)
			SourceRecordingStatusView(status: .recordingWithoutAudio)
			SourceRecordingStatusView(status: .recordingWithoutVideo)
			SourceRecordingStatusView(status: .unavailable)
			SourceRecordingStatusView(status: .notRecording)
		}
		.frame(maxWidth: .infinity, alignment: .leading)
	}
}
