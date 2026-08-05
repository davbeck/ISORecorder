import Testing
@testable import ISORecorderShared

@Suite("AV device name matcher")
struct AVDeviceNameMatcherTests {
	@Test func matchesSeparateUSBVideoAndAudioNames() {
		let match = AVDeviceNameMatcher.bestMatch(
			for: "USB Video",
			among: ["USB Digital Audio"],
		)

		#expect(match == "USB Digital Audio")
	}

	@Test func ignoresCasePunctuationAndRoleTerms() {
		let match = AVDeviceNameMatcher.bestMatch(
			for: "Logitech: HD Pro Webcam (C920)",
			among: ["LOGITECH HD-PRO C920 Microphone"],
		)

		#expect(match == "LOGITECH HD-PRO C920 Microphone")
	}

	@Test func exactNormalizedNameOutranksBaseName() {
		let index = AVDeviceNameMatcher.bestMatchIndex(
			for: "Acme Capture 4K",
			among: ["Acme 4K Audio", "ACME-capture-4k"],
		)

		#expect(index == 1)
	}

	@Test func acceptsStrongPartialBaseMatch() {
		let match = AVDeviceNameMatcher.bestMatch(
			for: "Blackmagic Design UltraStudio 4K Mini Video",
			among: ["Focusrite Scarlett 2i2 USB Audio", "Blackmagic UltraStudio 4K Mini Audio"],
		)

		#expect(match == "Blackmagic UltraStudio 4K Mini Audio")
	}

	@Test func doesNotMatchUnrelatedDevices() {
		let match = AVDeviceNameMatcher.bestMatch(
			for: "FaceTime HD Camera",
			among: ["Focusrite Scarlett 2i2 USB Audio", "MacBook Pro Microphone"],
		)

		#expect(match == nil)
	}

	@Test func equalBestBaseMatchesAreAmbiguous() {
		let index = AVDeviceNameMatcher.bestMatchIndex(
			for: "USB Video",
			among: ["USB Audio", "USB Digital Audio"],
		)

		#expect(index == nil)
	}

	@Test func duplicateExactMatchesAreAmbiguous() {
		let index = AVDeviceNameMatcher.bestMatchIndex(
			for: "DeckLink Mini Recorder",
			among: ["DeckLink Mini Recorder", "DeckLink Mini Recorder"],
		)

		#expect(index == nil)
	}

	@Test func candidateOrderDoesNotChangeUniqueMatch() {
		let candidates = ["Scarlett 2i2 USB Audio", "USB Digital Audio"]

		let forwardMatch = AVDeviceNameMatcher.bestMatch(for: "USB Video", among: candidates)
		let reverseMatch = AVDeviceNameMatcher.bestMatch(for: "USB Video", among: Array(candidates.reversed()))

		#expect(forwardMatch == "USB Digital Audio")
		#expect(reverseMatch == forwardMatch)
	}

	@Test func mutualMatchRejectsAudioSharedByDuplicateCameras() {
		let index = AVDeviceNameMatcher.mutuallyUniqueBestMatchIndex(
			forDeviceAt: 0,
			in: ["USB Video", "USB Camera"],
			among: ["USB Digital Audio"],
		)

		#expect(index == nil)
	}

	@Test func mutualMatchAcceptsUniqueCounterparts() {
		let index = AVDeviceNameMatcher.mutuallyUniqueBestMatchIndex(
			forDeviceAt: 0,
			in: ["USB Video", "FaceTime HD Camera"],
			among: ["USB Digital Audio", "MacBook Pro Microphone"],
		)

		#expect(index == 0)
	}

	@Test func emptyNamesDoNotMatch() {
		#expect(AVDeviceNameMatcher.bestMatch(for: "", among: [""]) == nil)
		#expect(AVDeviceNameMatcher.bestMatch(for: "USB Video", among: []) == nil)
	}
}
