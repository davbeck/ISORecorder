import Foundation

/// Finds likely counterparts for AVFoundation devices that publish their audio and video
/// components under separate names.
public enum AVDeviceNameMatcher {
	/// Returns the uniquely best matching candidate name, or `nil` when there is no
	/// meaningful match or the best score is shared by multiple candidates.
	public static func bestMatch(for deviceName: String, among candidateNames: [String]) -> String? {
		guard let index = bestMatchIndex(for: deviceName, among: candidateNames) else {
			return nil
		}

		return candidateNames[index]
	}

	/// Returns the index of the uniquely best matching candidate name.
	///
	/// Matching is case- and punctuation-insensitive. Generic role words such as
	/// "video", "audio", "camera", and "microphone" are ignored when comparing
	/// device base names. Equal best matches are treated as ambiguous rather than
	/// being resolved using candidate order.
	public static func bestMatchIndex(for deviceName: String, among candidateNames: [String]) -> Int? {
		let device = ParsedDeviceName(deviceName)
		guard !device.normalizedTokens.isEmpty else { return nil }

		var bestMatch: (index: Int, score: MatchScore)?
		var bestMatchIsAmbiguous = false

		for (index, candidateName) in candidateNames.enumerated() {
			let candidate = ParsedDeviceName(candidateName)
			guard let score = score(device, against: candidate) else { continue }

			guard let currentBest = bestMatch else {
				bestMatch = (index, score)
				continue
			}

			if score > currentBest.score {
				bestMatch = (index, score)
				bestMatchIsAmbiguous = false
			} else if score == currentBest.score {
				bestMatchIsAmbiguous = true
			}
		}

		guard !bestMatchIsAmbiguous else { return nil }
		return bestMatch?.index
	}

	/// Returns a match only when the selected candidate also uniquely prefers the
	/// originating device over every competing device.
	public static func mutuallyUniqueBestMatchIndex(
		forDeviceAt deviceIndex: Int,
		in deviceNames: [String],
		among candidateNames: [String],
	) -> Int? {
		guard deviceNames.indices.contains(deviceIndex) else { return nil }
		guard let candidateIndex = bestMatchIndex(
			for: deviceNames[deviceIndex],
			among: candidateNames,
		) else { return nil }
		guard bestMatchIndex(
			for: candidateNames[candidateIndex],
			among: deviceNames,
		) == deviceIndex else { return nil }

		return candidateIndex
	}

	private static func score(_ device: ParsedDeviceName, against candidate: ParsedDeviceName) -> MatchScore? {
		guard !candidate.normalizedTokens.isEmpty else { return nil }

		if device.normalizedTokens == candidate.normalizedTokens {
			return MatchScore(kind: .exactName)
		}

		if !device.baseTokens.isEmpty, device.baseTokens == candidate.baseTokens {
			return MatchScore(kind: .exactBaseName)
		}

		let deviceTokens = Set(device.baseTokens)
		let candidateTokens = Set(candidate.baseTokens)
		let commonTokens = deviceTokens.intersection(candidateTokens)
		let unionCount = deviceTokens.union(candidateTokens).count
		let specificCommonCount = commonTokens.subtracting(weakIdentityTerms).count

		// Fuzzy matches must share at least two base-name tokens (including one
		// meaningful identity token) and at least half of their combined vocabulary.
		// Exact base matches above intentionally allow short names such as "USB".
		guard commonTokens.count >= 2,
		      specificCommonCount >= 1,
		      unionCount > 0,
		      commonTokens.count * 2 >= unionCount
		else {
			return nil
		}

		return MatchScore(
			kind: .similarBaseName,
			similarity: commonTokens.count * 10_000 / unionCount,
			specificCommonCount: specificCommonCount,
			commonCount: commonTokens.count,
		)
	}

	private static let roleTerms: Set<String> = [
		"audio",
		"camera",
		"cameras",
		"capture",
		"capturer",
		"device",
		"digital",
		"feed",
		"input",
		"mic",
		"microphone",
		"microphones",
		"output",
		"recorder",
		"recording",
		"sound",
		"source",
		"stream",
		"video",
		"webcam",
		"webcams",
	]

	private static let weakIdentityTerms: Set<String> = [
		"4k",
		"av",
		"builtin",
		"external",
		"hd",
		"hdmi",
		"internal",
		"sdi",
		"uhd",
		"usb",
		"wireless",
	]

	private struct ParsedDeviceName {
		let normalizedTokens: [String]
		let baseTokens: [String]

		init(_ name: String) {
			let locale = Locale(identifier: "en_US_POSIX")
			let foldedName = name
				.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale)
				.lowercased(with: locale)
			let tokens = foldedName
				.components(separatedBy: CharacterSet.alphanumerics.inverted)
				.filter { !$0.isEmpty }

			self.normalizedTokens = tokens
			self.baseTokens = tokens.filter { !roleTerms.contains($0) }
		}
	}

	private struct MatchScore: Comparable {
		enum Kind: Int {
			case similarBaseName
			case exactBaseName
			case exactName
		}

		let kind: Kind
		var similarity = 0
		var specificCommonCount = 0
		var commonCount = 0

		static func < (lhs: MatchScore, rhs: MatchScore) -> Bool {
			if lhs.kind != rhs.kind {
				return lhs.kind.rawValue < rhs.kind.rawValue
			}
			if lhs.similarity != rhs.similarity {
				return lhs.similarity < rhs.similarity
			}
			if lhs.specificCommonCount != rhs.specificCommonCount {
				return lhs.specificCommonCount < rhs.specificCommonCount
			}

			return lhs.commonCount < rhs.commonCount
		}
	}
}
