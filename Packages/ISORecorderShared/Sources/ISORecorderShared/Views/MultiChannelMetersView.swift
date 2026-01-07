import SwiftUI

struct MultiChannelMetersView: View {
	var source: any FrameSource

	@State private var meter: FrameSourceAudioMeter?

	var body: some View {
		ZStack {
			if let meter {
				_MultiChannelMetersView(meter: meter)
			}
		}
		.task(id: source.sourceID) {
			if meter?.source.sourceID != source.sourceID {
				meter = .init(source: source)
			}
		}
	}
}

private struct _MultiChannelMetersView: View {
	var meter: FrameSourceAudioMeter

	var body: some View {
		VStack(alignment: .leading, spacing: 8) {
			let levels = meter.channelLevelsDB

			ForEach(levels.indices, id: \.self) { ch in
				HStack {
					LevelBar(db: levels[ch], max: meter.peakLevelsDB[ch])
				}
			}
		}
		.task {
			await meter.start()
		}
	}
}

// This type of scale is sometimes called a ballistic meter scale or uses VU-style weighting. It maximizes the useful visual information in a limited vertical space, making it easier to monitor levels at a glance without needing an impractically tall meter.Retry

private struct LevelBar: View {
	let db: Float?
	let max: Float?

	var body: some View {
		HStack(spacing: 1) {
			let scale = 5
			section(range: -60 ..< -45, increments: 1, color: .green)
			section(range: -45 ..< -30, increments: scale * 2, color: .green)
			section(range: -30 ..< -18, increments: scale * 3, color: .green)
			section(range: -18 ..< -15, increments: scale * 1, color: .yellow)
			section(range: -15 ..< -8, increments: scale * 2, color: .yellow)
			section(range: -8 ..< -5, increments: scale * 1, color: .red)
			section(range: -5 ..< 0, increments: scale * 1, color: .red)
		}
		.frame(height: 20)
		.padding(1)
		.background(Color(NSColor.textBackgroundColor))
		.animation(.spring(duration: 0.1), value: db)
	}

	@ViewBuilder
	private func section(range: Range<Float>, increments: Int, color: Color) -> some View {
		ForEach(range.divided(into: increments), id: \.self) { incrementRange in
			if let db, db > incrementRange.lowerBound || incrementRange.contains(max ?? db) {
				Rectangle()
					.fill(color)
			} else {
				Rectangle()
					.fill(color.secondary)
			}
		}
	}
}

extension Range where Bound: BinaryFloatingPoint {
	func divided(into increments: Int) -> [Range] {
		let length = self.upperBound - self.lowerBound
		let dividedLength = length / Bound(increments)

		return (0 ..< increments).map { increment in
			(dividedLength * Bound(increment) + lowerBound) ..< (dividedLength * Bound(increment + 1) + lowerBound)
		}
	}
}

 #Preview("Very Low") {
	 _MultiChannelMetersView(meter: .preview(level: -50))
		.frame(width: 300)
		.padding()
 }

 #Preview("Low") {
	 _MultiChannelMetersView(meter: .preview(level: -27))
		.frame(width: 300)
		.padding()
 }

 #Preview("Medium") {
	 _MultiChannelMetersView(meter: .preview(level: -13))
		.frame(width: 300)
		.padding()
 }

 #Preview("High") {
	 _MultiChannelMetersView(meter: .preview(level: -6))
		.frame(width: 300)
		.padding()
 }

 #Preview("Peak") {
	 _MultiChannelMetersView(meter: .preview(level: 0))
		.frame(width: 300)
		.padding()
 }
