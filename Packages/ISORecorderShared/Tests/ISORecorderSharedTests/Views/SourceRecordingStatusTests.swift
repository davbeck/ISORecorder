import Testing
@testable import ISORecorderShared

@Suite("Source recording status")
struct SourceRecordingStatusTests {
	@Test
	func idleStatusStaysQuiet() {
		let status = status(isRecording: false, isAvailable: false)
		#expect(status == .idle)
		#expect(!status.isVisible)
	}

	@Test
	func unavailableSourceIsAnError() {
		#expect(status(isAvailable: false) == .unavailable)
	}

	@Test
	func sourceWaitingForItsFirstFrameIsNeutral() {
		#expect(status(info: .init()) == .waiting)
	}

	@Test
	func healthyRecordingStaysQuiet() {
		let status = status(info: info(video: .recording))
		#expect(status == .recording)
		#expect(!status.isVisible)
	}

	@Test
	func videoGapIsAWarning() {
		var info = info(video: .recording)
		info.hasVideoGaps = true

		#expect(status(info: info) == .droppedVideoFrames)
	}

	@Test
	func audioGapIsAWarning() {
		var info = info(audio: .recording)
		info.hasAudioGaps = true

		#expect(
			status(
				expectsAudio: true,
				expectsVideo: false,
				info: info,
			) == .droppedAudio,
		)
	}

	@Test
	func provenLossStaysAWarningWhileRecordingRestarts() {
		var info = info()
		info.hasVideoGaps = true

		#expect(status(info: info) == .droppedVideoFrames)
	}

	@Test
	func audioAndVideoLossUsesCombinedWarning() {
		var info = info(video: .recording)
		info.hasVideoGaps = true
		info.hasAudioGaps = true

		#expect(status(info: info) == .droppedAudioAndVideo)
	}

	@Test
	func recoveredWriterFailureIsAWarning() {
		var info = info(video: .recording)
		info.wasInterrupted = true

		#expect(status(info: info) == .recordingInterrupted)
	}

	@Test
	func failedVideoTrackIsAWarningWhileAudioRecords() {
		#expect(
			status(
				expectsAudio: true,
				expectsVideo: true,
				info: info(audio: .recording, video: .failed),
			) == .recordingWithoutVideo,
		)
	}

	@Test
	func failedAudioTrackIsAWarningWhileVideoRecords() {
		#expect(
			status(
				expectsAudio: true,
				expectsVideo: true,
				info: info(audio: .failed, video: .recording),
			) == .recordingWithoutAudio,
		)
	}

	@Test
	func writerFailureIsAnErrorWhenNothingRecords() {
		#expect(status(info: info(video: .failed)) == .notRecording)
	}

	@Test
	func waitingTrackDoesNotCreateAWarningWhileAnotherTrackRecords() {
		#expect(
			status(
				expectsAudio: true,
				expectsVideo: true,
				info: info(audio: .waiting, video: .recording),
			) == .recording,
		)
	}

	private func status(
		isRecording: Bool = true,
		isAvailable: Bool = true,
		expectsAudio: Bool = false,
		expectsVideo: Bool = true,
		info: StreamSessionInfo? = nil,
	) -> SourceRecordingStatus {
		SourceRecordingStatus(
			isRecording: isRecording,
			isSourceAvailable: isAvailable,
			expectsAudio: expectsAudio,
			expectsVideo: expectsVideo,
			info: info,
		)
	}

	private func info(
		audio: RecordingTrackState = .waiting,
		video: RecordingTrackState = .waiting,
	) -> StreamSessionInfo {
		var info = StreamSessionInfo()
		info.audioState = audio
		info.videoState = video
		return info
	}
}
