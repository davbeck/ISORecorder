#!/usr/bin/env swift
import Darwin
import Foundation

struct ArchiveFailure: Error, LocalizedError {
	let message: String
	var errorDescription: String? { message }
}

func verify(_ archive: URL) throws -> String {
	let app = archive.appending(path: "Products/Applications/ISORemote.app")
	guard let bundle = Bundle(url: app), let info = bundle.infoDictionary,
	      let platforms = info["CFBundleSupportedPlatforms"] as? [String], let platform = platforms.first
	else { throw ArchiveFailure(message: "The archive does not contain an ISORemote application bundle.") }
	guard let services = info["NSBonjourServices"] as? [String],
	      services.contains("_isorecorder._tcp"), services.contains("_ndi._tcp"),
	      let usage = info["NSLocalNetworkUsageDescription"] as? String, !usage.isEmpty
	else { throw ArchiveFailure(message: "The app is missing its local-network discovery declarations.") }

	let resources: URL
	let runtime: URL
	switch platform {
	case "MacOSX":
		resources = app.appending(path: "Contents/Resources")
		runtime = app.appending(path: "Contents/Frameworks/libndi.dylib")
		guard FileManager.default.fileExists(atPath: runtime.path) else {
			throw ArchiveFailure(message: "The Mac app is missing its embedded NDI runtime.")
		}
	case "iPhoneOS":
		resources = app
		runtime = app.appending(path: "Frameworks/libndi.dylib")
		guard !FileManager.default.fileExists(atPath: runtime.path) else {
			throw ArchiveFailure(message: "The iOS app contains the macOS NDI runtime. iOS must link NDI statically.")
		}
	default: throw ArchiveFailure(message: "Unsupported archive platform: \(platform).")
	}
	for name in ["PrivacyInfo.xcprivacy", "NDI-Third-Party-Notices.txt"] {
		guard FileManager.default.fileExists(atPath: resources.appending(path: name).path) else {
			throw ArchiveFailure(message: "The app is missing \(name).")
		}
	}
	let assetInfo = Process()
	assetInfo.executableURL = URL(filePath: "/usr/bin/assetutil")
	assetInfo.arguments = ["--info", resources.appending(path: "Assets.car").path]
	let output = Pipe()
	assetInfo.standardOutput = output
	try assetInfo.run()
	let data = output.fileHandleForReading.readDataToEndOfFile()
	assetInfo.waitUntilExit()
	guard assetInfo.terminationStatus == 0,
	      let assets = try JSONSerialization.jsonObject(with: data) as? [[String: Any]]
	else { throw ArchiveFailure(message: "The app’s compiled assets could not be inspected.") }
	let accents = assets.filter { $0["AssetType"] as? String == "Color" && $0["Name"] as? String == "AccentColor" }
	guard !accents.isEmpty, accents.allSatisfy({ ($0["Color components"] as? [Double])?.last == 1 }) else {
		throw ArchiveFailure(message: "The app’s accent color must be fully opaque so controls remain visible.")
	}
	return platform
}

do {
	guard CommandLine.arguments.count == 2 else {
		throw ArchiveFailure(message: "Usage: bin/verify-remote-archive.swift <ISORemote.xcarchive>")
	}
	let platform = try verify(URL(filePath: CommandLine.arguments[1]))
	try FileHandle.standardOutput.write(contentsOf: Data("Verified \(platform) ISORemote archive.\n".utf8))
} catch {
	try? FileHandle.standardError.write(contentsOf: Data("Archive verification failed: \(error.localizedDescription)\n".utf8))
	exit(EXIT_FAILURE)
}
