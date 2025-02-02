import Foundation
import MulticamDashboardShared

final class NDIRecorder {
	let process = Process()
	let standardOutput = Pipe()
	let standardError = Pipe()
	let standardInput = Pipe()

	let input: Configuration.Input

	init(input: Configuration.Input) {
		self.input = input
	}

	func start() {
		do {
			process.standardOutput = standardOutput
			process.standardError = standardError
			process.standardInput = standardInput

			process.executableURL = Bundle.main.url(forAuxiliaryExecutable: "Application.Mac.NDI.Recording")

//			/Library/NDI\ SDK\ for\ Apple/bin/Application.Mac.NDI.Recording -i "MEVO-N648P (MEVO-N648P)" -u "ndi://name=MEVO-N648P%20(Mevo-N648P)" -o Test/Library/NDI\ SDK\ for\ Apple/bin/Application.Mac.NDI.DirectoryService
			let outputURL = URL.moviesDirectory
				.appending(component: "Livestream")
				.appending(component: Date.now.formatted(.iso8601.year().month().day()))
				.appending(component: input.name)
			process.arguments = [
				"-i",
				input.ndiSourceName,
				"-o",
				outputURL.path(percentEncoded: false),
			]
			try process.run()
		} catch {
			print("NDI Record failed", error)
		}
	}

	func stop() {
		try! standardInput.fileHandleForWriting
			.write(contentsOf: Data("<exit/>".utf8))
	}

	func chop() {
		try! standardInput.fileHandleForWriting
			.write(contentsOf: Data("<record_chop/>".utf8))
	}
}
