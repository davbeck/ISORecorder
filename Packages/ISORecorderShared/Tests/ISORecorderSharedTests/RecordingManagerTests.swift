import Clocks
import CustomDump
import Dependencies
import Foundation
import ProPresenter
import Sharing
import Testing
@testable import ISORecorderShared

@MainActor
@Suite(
	"RecordingManager",
	.dependency(\.continuousClock, TestClock()),
	.dependency(\.date, .constant(Date(timeIntervalSince1970: 1_000_000))),
)
struct RecordingManagerTests {
	@Shared(.configuration) var configuration

	init() {
		self.$configuration.withLock {
			$0.recordingDirectory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		}
	}

	@Test
	func sourcesReturnsConfiguredSources() async {
		$configuration.withLock {
			$0.sources = [
				.ndi("Camera 1"),
				.ndi("Camera 2", customName: "Main Stage"),
			]
		}

		withDependencies {
			$0.frameSource = FrameSourceFactory { source in
				MockFrameSource(id: source.connectionType)
			}
		} operation: {
			let manager = RecordingManager()

			let sources = manager.sources

			#expect(sources.count == 2)
			#expect(sources[0].id == configuration.sources[0].id)
			#expect(sources[1].id == configuration.sources[1].id)
			#expect(sources[0].connectionType == .ndi(name: "Camera 1"))
			#expect(sources[1].connectionType == .ndi(name: "Camera 2"))
			#expect(sources[1].name == "Main Stage")
		}
	}

	@Test
	func sourcesRetainsUnavailableFrameSources() {
		$configuration.withLock {
			$0.sources = [
				.ndi("Camera 1"),
				.ndi("Camera 2"),
			]
		}

		withDependencies {
			// Only create frame source for Camera 1
			$0.frameSource = FrameSourceFactory { source in
				if case .ndi(name: "Camera 1") = source.connectionType {
					return MockFrameSource(id: source.connectionType)
				}
				return nil
			}
		} operation: {
			let manager = RecordingManager()

			let sources = manager.sources

			#expect(sources.count == 2)
			#expect(sources[0].connectionType == .ndi(name: "Camera 1"))
			#expect(sources[0].frameSource != nil)
			#expect(sources[1].connectionType == .ndi(name: "Camera 2"))
			#expect(sources[1].frameSource == nil)
			#expect(sources[1].recorder == nil)
		}
	}

	@Test
	func sourcesReusesExistingFrameSources() {
		$configuration.withLock {
			$0.sources = [
				.ndi("Camera 1"),
			]
		}

		let createCount = LockIsolated(0)
		withDependencies {
			$0.frameSource = FrameSourceFactory { source in
				createCount.withValue { $0 += 1 }
				return MockFrameSource(id: source.connectionType)
			}
		} operation: {
			let manager = RecordingManager()

			// Access sources multiple times
			_ = manager.sources
			_ = manager.sources
			_ = manager.sources

			// Should only create one frame source
			#expect(createCount.value == 1)
		}
	}

	@Test
	func updatePropagatesFormatChangesToExistingFrameSources() async {
		let source = Source(
			connectionType: .videoDevice(id: "camera", audioID: "microphone"),
			defaultName: "Camera",
		)
		$configuration.withLock {
			$0.sources = [source]
		}

		let frameSource = MockFrameSource(id: source.connectionType)
		await withDependencies {
			$0.frameSource = FrameSourceFactory { _ in frameSource }
		} operation: {
			let manager = RecordingManager()
			_ = manager.sources

			let formatConfig = AVDeviceFormatConfig(
				mode: .specific(width: 1920, height: 1080, frameRate: 30),
			)
			var sourceWithUpdatedFormat = source
			sourceWithUpdatedFormat.avDeviceFormatConfig = formatConfig
			let updatedSource = sourceWithUpdatedFormat

			let updateTask = manager.update(source: updatedSource)
			await updateTask?.value

			#expect(frameSource.formatConfigs == [formatConfig])
		}
	}

	@Test
	func recorderCommandsPreserveUpdateChopUpdateOrder() async throws {
		let queue = RecorderCommandQueue<RecorderCommandTarget>()
		let recorder = RecorderCommandTarget()
		let events = LockIsolated<[RecorderCommandEvent]>([])
		let firstUpdateStarted = RecordingManagerTestGate()
		let firstUpdateRelease = RecordingManagerTestGate()

		queue.enqueue(for: recorder) { _ in
			events.withValue { $0.append(.update(1)) }
			await firstUpdateStarted.open()
			await firstUpdateRelease.wait()
		}
		queue.enqueue(for: recorder) { _ in
			events.withValue { $0.append(.chop) }
		}
		let finalTask = try #require(queue.enqueue(for: recorder) { _ in
			events.withValue { $0.append(.update(2)) }
		})

		await firstUpdateStarted.wait()
		await Task.megaYield()
		expectNoDifference(events.value, [.update(1)])

		await firstUpdateRelease.open()
		await finalTask.value
		expectNoDifference(events.value, [.update(1), .chop, .update(2)])
	}

	@Test
	func finishingRecorderDrainsCommandsAndRejectsNewCommands() async {
		let queue = RecorderCommandQueue<RecorderCommandTarget>()
		let recorder = RecorderCommandTarget()
		let events = LockIsolated<[RecorderCommandEvent]>([])
		let updateStarted = RecordingManagerTestGate()
		let updateRelease = RecordingManagerTestGate()

		queue.enqueue(for: recorder) { _ in
			events.withValue { $0.append(.update(1)) }
			await updateStarted.open()
			await updateRelease.wait()
		}
		let finishTask = queue.finish(recorder) { _ in
			events.withValue { $0.append(.stop) }
		}
		let rejectedTask = queue.enqueue(for: recorder) { _ in
			events.withValue { $0.append(.update(2)) }
		}

		#expect(rejectedTask == nil)
		await updateStarted.wait()
		await Task.megaYield()
		expectNoDifference(events.value, [.update(1)])

		await updateRelease.open()
		await finishTask.value
		expectNoDifference(events.value, [.update(1), .stop])
		queue.remove(recorder)
	}

	@Test
	func sourcesReturnsEmptyWhenNoSourcesConfigured() {
		$configuration.withLock {
			$0.sources = []
		}

		withDependencies {
			$0.frameSource = FrameSourceFactory { source in
				MockFrameSource(id: source.connectionType)
			}
		} operation: {
			let manager = RecordingManager()

			let sources = manager.sources

			#expect(sources.isEmpty)
		}
	}

	// MARK: - Recording destination

	@Test
	func recordingDirectoryFallsBackAndReturnsToPreferredDirectory() async {
		let preferredDirectory = URL(filePath: "/Volumes/Recorder/Recordings")
		let availableDirectories = LockIsolated(Set<URL>())
		let clock = TestClock()
		$configuration.withLock {
			$0.recordingDirectory = preferredDirectory
		}

		await withDependencies {
			$0.continuousClock = clock
			$0.recordingDestinationAvailability = RecordingDestinationAvailability { directory in
				availableDirectories.value.contains(directory)
			}
		} operation: {
			let manager = RecordingManager()
			manager.trackRecordingDirectory()

			expectNoDifference(manager.recordingDirectory, Configuration.defaultRecordingDirectoryURL)
			expectNoDifference(manager.isUsingFallbackRecordingDirectory, true)

			_ = availableDirectories.withValue { $0.insert(preferredDirectory) }
			await Task.megaYield()
			await clock.advance(by: RecordingManager.recordingDirectoryRefreshInterval)

			expectNoDifference(manager.recordingDirectory, preferredDirectory)
			expectNoDifference(manager.isUsingFallbackRecordingDirectory, false)

			_ = availableDirectories.withValue { $0.remove(preferredDirectory) }
			await clock.advance(by: RecordingManager.recordingDirectoryRefreshInterval)

			expectNoDifference(manager.recordingDirectory, Configuration.defaultRecordingDirectoryURL)
			expectNoDifference(manager.isUsingFallbackRecordingDirectory, true)
		}
	}

	@Test
	func recordingDirectoryUpdatesImmediatelyWhenPreferenceChanges() {
		let firstDirectory = URL(filePath: "/Volumes/First/Recordings")
		let secondDirectory = URL(filePath: "/Volumes/Second/Recordings")
		let clock = TestClock()
		$configuration.withLock {
			$0.recordingDirectory = firstDirectory
		}

		withDependencies {
			$0.continuousClock = clock
			$0.recordingDestinationAvailability = RecordingDestinationAvailability { _ in true }
		} operation: {
			let manager = RecordingManager()
			manager.trackRecordingDirectory()
			expectNoDifference(manager.recordingDirectory, firstDirectory)

			$configuration.withLock {
				$0.recordingDirectory = secondDirectory
			}
			RunLoop.main.run(until: Date())

			expectNoDifference(manager.recordingDirectory, secondDirectory)
			expectNoDifference(manager.isUsingFallbackRecordingDirectory, false)
		}
	}

	@Test
	func automaticMountDefersFallbackWarningUntilRecordingStarts() async {
		let preferredDirectory = URL(filePath: "/Volumes/Recordings/ISO")
		$configuration.withLock {
			$0.recordingDirectory = preferredDirectory
			$0.recordingVolumeRelativePath = "ISO"
			$0.recordingVolumeName = "Recordings"
			$0.automaticallyMountRecordingVolume = true
		}

		await withDependencies {
			$0.recordingDestinationAvailability = RecordingDestinationAvailability { directory in
				directory == Configuration.defaultRecordingDirectoryURL
			}
			$0.recordingVolumeController.mount = { _ in nil }
		} operation: {
			let manager = RecordingManager()
			manager.updateRecordingDirectory()

			expectNoDifference(manager.recordingDirectory, Configuration.defaultRecordingDirectoryURL)
			expectNoDifference(manager.isUsingFallbackRecordingDirectory, true)
			expectNoDifference(manager.shouldShowFallbackRecordingDirectoryWarning, false)

			await manager.setActive(true)

			expectNoDifference(manager.shouldShowFallbackRecordingDirectoryWarning, true)
		}
	}

	@Test
	func recordingStartUsesResolvedPathWithoutMounting() async {
		let preferredDirectory = URL(filePath: "/Volumes/Recordings/ISO")
		let volumeURL = URL(filePath: "/Volumes/Recordings")
		let identity = RecordingVolumeIdentity(
			relativePath: "ISO",
			name: "Recordings",
			uuid: UUID(uuidString: "E3D913B8-C793-41DC-AD85-50C6EEDC2B84"),
		)
		let mountCalls = LockIsolated<[RecordingVolumeIdentity]>([])
		$configuration.withLock {
			$0.recordingDirectory = preferredDirectory
			$0.recordingVolumeRelativePath = identity.relativePath
			$0.recordingVolumeName = identity.name
			$0.recordingVolumeUUID = identity.uuid
			$0.automaticallyMountRecordingVolume = true
		}

		await withDependencies {
			$0.recordingDestinationAvailability = RecordingDestinationAvailability { directory in
				directory == preferredDirectory
			}
			$0.recordingVolumeController = RecordingVolumeController(
				information: { directory in
					guard directory == preferredDirectory else { return nil }
					return RecordingVolumeInformation(
						identity: identity,
						mountedVolumeURL: volumeURL,
						isExternal: true,
					)
				},
				mount: { identity in
					mountCalls.withValue { $0.append(identity) }
					return volumeURL
				},
				unmount: { _ in },
			)
		} operation: {
			let manager = RecordingManager()

			await manager.setActive(true)

			expectNoDifference(mountCalls.value, [])
			expectNoDifference(manager.recordingDirectory, preferredDirectory)
			expectNoDifference(manager.isActive, true)
		}
	}

	@Test
	func resolvedLegacyRecordingPathSavesItsVolumeUUID() {
		let preferredDirectory = URL(filePath: "/Volumes/Recordings/ISO")
		let volumeURL = URL(filePath: "/Volumes/Recordings")
		let uuid = UUID(uuidString: "E3D913B8-C793-41DC-AD85-50C6EEDC2B84")
		$configuration.withLock {
			$0.recordingDirectory = preferredDirectory
			$0.recordingVolumeRelativePath = "ISO"
			$0.recordingVolumeName = "Recordings"
			$0.recordingVolumeUUID = nil
		}

		withDependencies {
			$0.recordingDestinationAvailability = RecordingDestinationAvailability { directory in
				directory == preferredDirectory
			}
			$0.recordingVolumeController = RecordingVolumeController(
				information: { directory in
					guard directory == preferredDirectory else { return nil }
					return RecordingVolumeInformation(
						identity: RecordingVolumeIdentity(
							relativePath: "ISO",
							name: "Recordings",
							uuid: uuid,
						),
						mountedVolumeURL: volumeURL,
						isExternal: true,
					)
				},
				mount: { _ in nil },
				unmount: { _ in },
			)
		} operation: {
			let manager = RecordingManager()

			manager.updateRecordingDirectory()

			expectNoDifference(configuration.recordingVolumeRelativePath, "ISO")
			expectNoDifference(configuration.recordingVolumeName, "Recordings")
			expectNoDifference(configuration.recordingVolumeUUID, uuid)
		}
	}

	@Test
	func recordingStartMountsSavedVolumeAndUsesItsActualMountPoint() async {
		let preferredDirectory = URL(filePath: "/Volumes/Recordings/ISO")
		let volumeURL = URL(filePath: "/Volumes/Recordings 1")
		let mountedDirectory = volumeURL.appending(component: "ISO", directoryHint: .isDirectory)
		let identity = RecordingVolumeIdentity(
			relativePath: "ISO",
			name: "Recordings",
			uuid: UUID(uuidString: "E3D913B8-C793-41DC-AD85-50C6EEDC2B84"),
		)
		let mountCalls = LockIsolated<[RecordingVolumeIdentity]>([])
		$configuration.withLock {
			$0.recordingDirectory = preferredDirectory
			$0.recordingVolumeRelativePath = identity.relativePath
			$0.recordingVolumeName = identity.name
			$0.recordingVolumeUUID = identity.uuid
			$0.automaticallyMountRecordingVolume = true
		}

		await withDependencies {
			$0.recordingDestinationAvailability = RecordingDestinationAvailability { directory in
				directory == mountedDirectory
			}
			$0.recordingVolumeController = RecordingVolumeController(
				information: { directory in
					guard directory == mountedDirectory else { return nil }
					return RecordingVolumeInformation(
						identity: identity,
						mountedVolumeURL: volumeURL,
						isExternal: true,
					)
				},
				mount: { mountedIdentity in
					mountCalls.withValue { $0.append(mountedIdentity) }
					return volumeURL
				},
				unmount: { _ in },
			)
		} operation: {
			let manager = RecordingManager()

			await manager.setActive(true)

			expectNoDifference(mountCalls.value, [identity])
			expectNoDifference(manager.recordingDirectory, mountedDirectory)
			expectNoDifference(manager.isUsingFallbackRecordingDirectory, false)
			expectNoDifference(manager.isActive, true)
		}
	}

	@Test
	func recordingStartShowsProgressWhileMounting() async {
		let preferredDirectory = URL(filePath: "/Volumes/Recordings/ISO")
		let volumeURL = URL(filePath: "/Volumes/Recordings")
		let mountStarted = RecordingManagerTestGate()
		let mountRelease = RecordingManagerTestGate()
		$configuration.withLock {
			$0.recordingDirectory = preferredDirectory
			$0.recordingVolumeRelativePath = "ISO"
			$0.recordingVolumeName = "Recordings"
			$0.automaticallyMountRecordingVolume = true
		}

		await withDependencies {
			$0.recordingDestinationAvailability = RecordingDestinationAvailability { directory in
				directory == volumeURL.appending(component: "ISO", directoryHint: .isDirectory)
			}
			$0.recordingVolumeController = RecordingVolumeController(
				information: { _ in nil },
				mount: { _ in
					await mountStarted.open()
					await mountRelease.wait()
					return volumeURL
				},
				unmount: { _ in },
			)
		} operation: {
			let manager = RecordingManager()
			let startTask = Task { await manager.setActive(true) }
			await mountStarted.wait()

			expectNoDifference(manager.isStartingRecording, true)
			expectNoDifference(manager.isStoppingRecording, false)
			expectNoDifference(manager.isActive, false)

			await mountRelease.open()
			await startTask.value

			expectNoDifference(manager.isStartingRecording, false)
			expectNoDifference(manager.isActive, true)
		}
	}

	@Test
	func canceledRecordingStartUnmountsTheVolumeItMounted() async {
		let preferredDirectory = URL(filePath: "/Volumes/Recordings/ISO")
		let volumeURL = URL(filePath: "/Volumes/Recordings")
		let mountedDirectory = volumeURL.appending(component: "ISO", directoryHint: .isDirectory)
		let mountStarted = RecordingManagerTestGate()
		let mountRelease = RecordingManagerTestGate()
		let unmountCalls = LockIsolated<[URL]>([])
		let identity = RecordingVolumeIdentity(relativePath: "ISO", name: "Recordings", uuid: nil)
		$configuration.withLock {
			$0.recordingDirectory = preferredDirectory
			$0.recordingVolumeRelativePath = identity.relativePath
			$0.recordingVolumeName = identity.name
			$0.automaticallyMountRecordingVolume = true
			$0.automaticallyUnmountRecordingVolume = true
		}

		await withDependencies {
			$0.recordingDestinationAvailability = RecordingDestinationAvailability { directory in
				directory == mountedDirectory
			}
			$0.recordingVolumeController = RecordingVolumeController(
				information: { directory in
					guard directory == mountedDirectory else { return nil }
					return RecordingVolumeInformation(
						identity: identity,
						mountedVolumeURL: volumeURL,
						isExternal: true,
					)
				},
				mount: { _ in
					await mountStarted.open()
					await mountRelease.wait()
					return volumeURL
				},
				unmount: { url in unmountCalls.withValue { $0.append(url) } },
			)
		} operation: {
			let manager = RecordingManager()
			let startTask = Task { await manager.setActive(true) }
			await mountStarted.wait()
			let stopTask = Task { await manager.setActive(false) }
			await Task.megaYield()

			await mountRelease.open()
			await startTask.value
			await stopTask.value

			expectNoDifference(unmountCalls.value, [volumeURL])
			expectNoDifference(manager.isActive, false)
			expectNoDifference(manager.isStartingRecording, false)
		}
	}

	@Test
	func fallbackRecordingDoesNotTryToUnmountTheInternalVolume() async {
		let preferredDirectory = URL(filePath: "/Volumes/Recordings/ISO")
		let internalVolumeURL = URL(filePath: "/")
		let unmountCalls = LockIsolated<[URL]>([])
		$configuration.withLock {
			$0.recordingDirectory = preferredDirectory
			$0.recordingVolumeRelativePath = "ISO"
			$0.recordingVolumeName = "Recordings"
			$0.automaticallyMountRecordingVolume = true
			$0.automaticallyUnmountRecordingVolume = true
		}

		await withDependencies {
			$0.recordingDestinationAvailability = RecordingDestinationAvailability { directory in
				directory == Configuration.defaultRecordingDirectoryURL
			}
			$0.recordingVolumeController = RecordingVolumeController(
				information: { directory in
					guard directory == Configuration.defaultRecordingDirectoryURL else { return nil }
					return RecordingVolumeInformation(
						identity: RecordingVolumeIdentity(relativePath: "", name: "Macintosh HD", uuid: nil),
						mountedVolumeURL: internalVolumeURL,
						isExternal: false,
					)
				},
				mount: { _ in nil },
				unmount: { url in unmountCalls.withValue { $0.append(url) } },
			)
		} operation: {
			let manager = RecordingManager()

			await manager.setActive(true)
			await manager.setActive(false)

			expectNoDifference(unmountCalls.value, [])
			expectNoDifference(manager.recordingDirectory, Configuration.defaultRecordingDirectoryURL)
		}
	}

	@Test
	func recordingStopUnmountsDriveThatWasAlreadyMounted() async {
		let preferredDirectory = URL(filePath: "/Volumes/Recordings/ISO")
		let volumeURL = URL(filePath: "/Volumes/Recordings")
		let unmountCalls = LockIsolated<[URL]>([])
		let identity = RecordingVolumeIdentity(relativePath: "ISO", name: "Recordings", uuid: nil)
		$configuration.withLock {
			$0.recordingDirectory = preferredDirectory
			$0.recordingVolumeRelativePath = identity.relativePath
			$0.recordingVolumeName = identity.name
			$0.automaticallyMountRecordingVolume = true
			$0.automaticallyUnmountRecordingVolume = true
		}

		await withDependencies {
			$0.recordingDestinationAvailability = RecordingDestinationAvailability { directory in
				directory == preferredDirectory
			}
			$0.recordingVolumeController = RecordingVolumeController(
				information: { directory in
					guard directory == preferredDirectory else { return nil }
					return RecordingVolumeInformation(
						identity: identity,
						mountedVolumeURL: volumeURL,
						isExternal: true,
					)
				},
				mount: { _ in Issue.record("A resolved recording path should not be mounted")
					return nil
				},
				unmount: { url in unmountCalls.withValue { $0.append(url) } },
			)
		} operation: {
			let manager = RecordingManager()
			await manager.setActive(true)

			await manager.setActive(false)

			expectNoDifference(unmountCalls.value, [volumeURL])
			expectNoDifference(manager.isActive, false)
		}
	}

	@Test
	func recordingStopShowsProgressWhileUnmounting() async {
		let preferredDirectory = URL(filePath: "/Volumes/Recordings/ISO")
		let volumeURL = URL(filePath: "/Volumes/Recordings")
		let unmountStarted = RecordingManagerTestGate()
		let unmountRelease = RecordingManagerTestGate()
		let identity = RecordingVolumeIdentity(relativePath: "ISO", name: "Recordings", uuid: nil)
		$configuration.withLock {
			$0.recordingDirectory = preferredDirectory
			$0.recordingVolumeRelativePath = identity.relativePath
			$0.recordingVolumeName = identity.name
			$0.automaticallyMountRecordingVolume = true
			$0.automaticallyUnmountRecordingVolume = true
		}

		await withDependencies {
			$0.recordingDestinationAvailability = RecordingDestinationAvailability { directory in
				directory == preferredDirectory
			}
			$0.recordingVolumeController = RecordingVolumeController(
				information: { directory in
					guard directory == preferredDirectory else { return nil }
					return RecordingVolumeInformation(
						identity: identity,
						mountedVolumeURL: volumeURL,
						isExternal: true,
					)
				},
				mount: { _ in nil },
				unmount: { _ in
					await unmountStarted.open()
					await unmountRelease.wait()
				},
			)
		} operation: {
			let manager = RecordingManager()
			await manager.setActive(true)
			let stopTask = Task { await manager.setActive(false) }
			await unmountStarted.wait()

			expectNoDifference(manager.isStartingRecording, false)
			expectNoDifference(manager.isStoppingRecording, true)
			expectNoDifference(manager.isActive, false)

			await unmountRelease.open()
			await stopTask.value

			expectNoDifference(manager.isStoppingRecording, false)
		}
	}

	@Test
	func deletesOldRecordingsWhenEnabled() async {
		let now = Date(timeIntervalSince1970: 1_787_000_000)
		var calendar = Calendar(identifier: .gregorian)
		calendar.timeZone = TimeZone(secondsFromGMT: 0)!
		let calls = LockIsolated<[(URL, Date, Calendar)]>([])
		$configuration.withLock {
			$0.automaticallyDeleteOldRecordings = true
		}

		await withDependencies {
			$0.date = .constant(now)
			$0.calendar = calendar
			$0.recordingRetention = RecordingRetention { directory, now, calendar in
				calls.withValue { $0.append((directory, now, calendar)) }
				return []
			}
		} operation: {
			let manager = RecordingManager()
			manager.updateRecordingDirectory()

			await manager.deleteOldRecordingsIfNeeded()

			expectNoDifference(calls.value.count, 1)
			expectNoDifference(calls.value.first?.0, configuration.recordingDirectory)
			expectNoDifference(calls.value.first?.1, now)
			expectNoDifference(calls.value.first?.2, calendar)
		}
	}

	@Test
	func doesNotDeleteOldRecordingsWhenDisabled() async {
		let calls = LockIsolated(0)
		$configuration.withLock {
			$0.automaticallyDeleteOldRecordings = false
		}

		await withDependencies {
			$0.recordingRetention = RecordingRetention { _, _, _ in
				calls.withValue { $0 += 1 }
				return []
			}
		} operation: {
			let manager = RecordingManager()

			await manager.deleteOldRecordingsIfNeeded()

			expectNoDifference(calls.value, 0)
		}
	}

	@Test(.timeLimit(.minutes(1)))
	func checksRetentionWhenRecordingStartsAndEveryFiveMinutes() async {
		let clock = TestClock()
		let priorities = LockIsolated<[TaskPriority]>([])
		let calls = AsyncStream<TaskPriority>.makeStream()
		var iterator = calls.stream.makeAsyncIterator()
		$configuration.withLock {
			$0.automaticallyDeleteOldRecordings = true
		}

		await withDependencies {
			$0.continuousClock = clock
			$0.date = .constant(Date(timeIntervalSince1970: 1_787_000_000))
			$0.calendar = Calendar(identifier: .gregorian)
			$0.recordingRetention = RecordingRetention { _, _, _ in
				priorities.withValue { $0.append(Task.currentPriority) }
				calls.continuation.yield(Task.currentPriority)
				return []
			}
		} operation: {
			let manager = RecordingManager()
			await Task.megaYield()
			expectNoDifference(priorities.value, [])

			manager.isActive = true
			let firstCall = await iterator.next(isolation: #isolation)
			#expect(firstCall == .utility)
			expectNoDifference(priorities.value, [.utility])

			await clock.advance(by: RecordingManager.recordingRetentionInterval)
			let secondCall = await iterator.next(isolation: #isolation)
			#expect(secondCall == .utility)
			expectNoDifference(priorities.value, [.utility, .utility])

			manager.isActive = false
			await Task.megaYield()
			await clock.advance(by: RecordingManager.recordingRetentionInterval)
			expectNoDifference(priorities.value, [.utility, .utility])
		}
	}

	// MARK: - trackCapture

	@Test
	func trackCaptureCreatesRecordersWhenActive() {
		$configuration.withLock {
			$0.sources = [
				.ndi("Camera 1"),
				.ndi("Camera 2"),
			]
		}

		withDependencies {
			$0.frameSource = FrameSourceFactory { source in
				MockFrameSource(id: source.connectionType)
			}
		} operation: {
			let manager = RecordingManager()
			manager.trackCapture()

			// Initially no recorders (isActive is false)
			#expect(manager.sources.allSatisfy { $0.recorder == nil })

			// Activate - observation should trigger update
			manager.isActive = true
			RunLoop.main.run(until: Date())

			// Now should have recorders
			let sources = manager.sources
			#expect(sources.count == 2)
			#expect(sources.allSatisfy { $0.recorder != nil })
		}
	}

	@Test
	func trackCaptureClearsRecordersWhenInactive() {
		$configuration.withLock {
			$0.sources = [
				.ndi("Camera 1"),
			]
		}

		withDependencies {
			$0.frameSource = FrameSourceFactory { source in
				MockFrameSource(id: source.connectionType)
			}
		} operation: {
			let manager = RecordingManager()
			manager.isActive = true
			manager.trackCapture()

			#expect(manager.sources.first?.recorder != nil)

			// Deactivate - observation should trigger update
			manager.isActive = false
			RunLoop.main.run(until: Date())

			// Recorders should be cleared
			#expect(manager.sources.first?.recorder == nil)
		}
	}

	@Test
	func trackCaptureRemovesRecordersForRemovedSources() {
		$configuration.withLock {
			$0.sources = [
				.ndi("Camera 1"),
				.ndi("Camera 2"),
			]
		}

		withDependencies {
			$0.frameSource = FrameSourceFactory { source in
				MockFrameSource(id: source.connectionType)
			}
		} operation: {
			let manager = RecordingManager()
			manager.isActive = true
			manager.trackCapture()

			#expect(manager.sources.count == 2)
			#expect(manager.sources.allSatisfy { $0.recorder != nil })

			// Remove one source - observation should trigger update
			$configuration.withLock {
				$0.sources = [.ndi("Camera 1")]
			}
			RunLoop.main.run(until: Date())

			// Should only have one recorder now
			let sources = manager.sources
			#expect(sources.count == 1)
			#expect(sources[0].connectionType == .ndi(name: "Camera 1"))
			#expect(sources[0].recorder != nil)
		}
	}

	@Test
	func trackCaptureKeepsRecorderWhenNameChanges() {
		let sourceID = UUID()
		$configuration.withLock {
			$0.sources = [
				Source(
					id: sourceID,
					connectionType: .ndi(name: "Camera 1"),
					customName: "",
					defaultName: "Camera 1",
				),
			]
		}

		withDependencies {
			$0.frameSource = FrameSourceFactory { source in
				MockFrameSource(id: source.connectionType)
			}
		} operation: {
			let manager = RecordingManager()
			manager.isActive = true
			manager.trackCapture()

			// Verify initial recorder
			let initialRecorder = manager.sources.first?.recorder
			#expect(initialRecorder != nil)
			#expect(manager.sources.first?.name == "Camera 1")

			// Change only the custom name (connection stays the same)
			$configuration.withLock {
				$0.sources = [
					Source(
						id: sourceID,
						connectionType: .ndi(name: "Camera 1"),
						customName: "Main Stage Camera",
						defaultName: "Camera 1",
					),
				]
			}
			RunLoop.main.run(until: Date())

			// Name should be updated
			#expect(manager.sources.first?.name == "Main Stage Camera")

			// The recorder should be the same instance (not replaced)
			let sameRecorder = manager.sources.first?.recorder
			#expect(sameRecorder === initialRecorder)
		}
	}

	@Test
	func trackCaptureReplacesRecorderWhenConnectionChanges() {
		let sourceID = UUID()
		$configuration.withLock {
			$0.sources = [
				Source(
					id: sourceID,
					connectionType: .ndi(name: "Camera 1"),
					defaultName: "Camera 1",
				),
			]
		}

		withDependencies {
			$0.frameSource = FrameSourceFactory { source in
				MockFrameSource(id: source.connectionType)
			}
		} operation: {
			let manager = RecordingManager()
			manager.isActive = true
			manager.trackCapture()

			// Verify initial recorder
			let initialRecorder = manager.sources.first?.recorder
			#expect(initialRecorder != nil)
			#expect(manager.sources.first?.connectionType == .ndi(name: "Camera 1"))

			// Change the connection (different NDI source)
			$configuration.withLock {
				$0.sources = [
					Source(
						id: sourceID,
						connectionType: .ndi(name: "Camera 2"),
						defaultName: "Camera 2",
					),
				]
			}
			RunLoop.main.run(until: Date())

			// Should have a new recorder with the new connection
			let newRecorder = manager.sources.first?.recorder
			#expect(newRecorder != nil)
			#expect(manager.sources.first?.connectionType == .ndi(name: "Camera 2"))

			// The recorder should be different (old one stopped, new one created)
			#expect(initialRecorder !== newRecorder)
		}
	}

	@Test
	func trackCaptureDoesNotCreateRecordersWhenInactive() {
		$configuration.withLock {
			$0.sources = [
				.ndi("Camera 1"),
			]
		}

		withDependencies {
			$0.frameSource = FrameSourceFactory { source in
				MockFrameSource(id: source.connectionType)
			}
		} operation: {
			let manager = RecordingManager()

			// isActive is false by default
			#expect(manager.isActive == false)
			manager.trackCapture()

			// Should not have any recorders
			#expect(manager.sources.first?.recorder == nil)
		}
	}

	@Test
	func unavailableSourceStartsRecordingWhenItBecomesAvailable() async {
		$configuration.withLock {
			$0.sources = [.ndi("Camera 1")]
		}

		let isAvailable = LockIsolated(false)
		let clock = TestClock()
		await withDependencies {
			$0.continuousClock = clock
			$0.frameSource = FrameSourceFactory { source in
				guard isAvailable.value else { return nil }
				return MockFrameSource(id: source.connectionType)
			}
		} operation: {
			let manager = RecordingManager()
			manager.isActive = true
			manager.trackCapture()
			manager.trackUnavailableSources()

			#expect(manager.sources.first?.frameSource == nil)
			#expect(manager.sources.first?.recorder == nil)

			isAvailable.withValue { $0 = true }
			await Task.megaYield()
			await clock.advance(by: RecordingManager.unavailableSourceRefreshInterval)

			#expect(manager.sources.first?.frameSource != nil)
			#expect(manager.sources.first?.recorder != nil)

			manager.isActive = false
			manager.trackCapture()
		}
	}

	// MARK: - ProPresenter Integration

	@Test
	func trackIsActiveSetsActiveWhenCaptureStatusIsActive() async {
		$configuration.withLock {
			$0.proPresenter.startAndStopOnCapture = true
		}

		let mock = ProPresenterClientMock(baseURL: URL(string: "http://localhost:50001")!)
		mock.captureStatus = CaptureStatus.stub(status: .active)

		await withDependencies {
			$0.proPresenter = ProPresenterDependency(
				client: { ProPresenterClient(mock) },
			)
		} operation: {
			let manager = RecordingManager()

			#expect(manager.isActive == false)

			manager.trackIsActive()
			await manager.proPresenterRecordingTransitionTask?.value

			#expect(manager.isActive == true)
		}
	}

	@Test
	func trackIsActiveUpdatesWhenCaptureStatusChanges() async {
		$configuration.withLock {
			$0.proPresenter.startAndStopOnCapture = true
		}

		let mock = ProPresenterClientMock(baseURL: URL(string: "http://localhost:50001")!)
		mock.captureStatus = CaptureStatus.stub(status: .inactive)

		await withDependencies {
			$0.proPresenter = ProPresenterDependency(
				client: { ProPresenterClient(mock) },
			)
		} operation: {
			let manager = RecordingManager()
			manager.trackIsActive()

			#expect(manager.isActive == false)

			// Change capture status to active - observation should trigger update
			mock.captureStatus = CaptureStatus.stub(status: .active)
			await MainActor.run { RunLoop.main.run(until: Date()) }
			await manager.proPresenterRecordingTransitionTask?.value

			#expect(manager.isActive == true)

			// Change back to inactive
			mock.captureStatus = CaptureStatus.stub(status: .inactive)
			await MainActor.run { RunLoop.main.run(until: Date()) }
			await manager.proPresenterRecordingTransitionTask?.value

			#expect(manager.isActive == false)
		}
	}

	@Test
	func trackIsActiveSetsInactiveWhenCaptureStatusIsInactive() async {
		$configuration.withLock {
			$0.proPresenter.startAndStopOnCapture = true
		}

		let mock = ProPresenterClientMock(baseURL: URL(string: "http://localhost:50001")!)
		mock.captureStatus = CaptureStatus.stub(status: .inactive)

		await withDependencies {
			$0.proPresenter = ProPresenterDependency(
				client: { ProPresenterClient(mock) },
			)
		} operation: {
			let manager = RecordingManager()
			manager.isActive = true // Start active

			manager.trackIsActive()
			await manager.proPresenterRecordingTransitionTask?.value

			#expect(manager.isActive == false)
		}
	}

	@Test
	func trackIsActiveDoesNotAffectActiveWhenStartAndStopDisabled() {
		$configuration.withLock {
			$0.proPresenter.startAndStopOnCapture = false
		}

		let mock = ProPresenterClientMock(baseURL: URL(string: "http://localhost:50001")!)
		mock.captureStatus = CaptureStatus.stub(status: .active)

		withDependencies {
			$0.proPresenter = ProPresenterDependency(
				client: { ProPresenterClient(mock) },
			)
		} operation: {
			let manager = RecordingManager()

			#expect(manager.isActive == false)

			manager.trackIsActive()

			// Should remain false since startAndStopOnCapture is disabled
			#expect(manager.isActive == false)
		}
	}

	@Test
	func trackIsActiveDoesNotChangeWhenNoClient() {
		$configuration.withLock {
			$0.proPresenter.startAndStopOnCapture = true
		}

		withDependencies {
			$0.proPresenter = ProPresenterDependency(
				client: { nil },
			)
		} operation: {
			let manager = RecordingManager()
			manager.isActive = true // Start active

			manager.trackIsActive()

			// Should remain true since there's no client
			#expect(manager.isActive == true)
		}
	}

	@Test
	func trackProPresenterItemUpdatesCurrentItemName() {
		let mock = ProPresenterClientMock(baseURL: URL(string: "http://localhost:50001")!)
		mock.currentItemName = "Song Title"

		withDependencies {
			$0.proPresenter = ProPresenterDependency(
				client: { ProPresenterClient(mock) },
			)
		} operation: {
			let manager = RecordingManager()

			#expect(manager.currentItemName == "")

			manager.trackProPresenterItem()

			#expect(manager.currentItemName == "Song Title")
			#expect(manager.currentItemID == mock.currentItemID)
		}
	}

	@Test
	func trackProPresenterItemUpdatesWhenItemChanges() {
		let mock = ProPresenterClientMock(baseURL: URL(string: "http://localhost:50001")!)
		mock.currentItemName = "First Song"

		withDependencies {
			$0.proPresenter = ProPresenterDependency(
				client: { ProPresenterClient(mock) },
			)
		} operation: {
			let manager = RecordingManager()
			manager.trackProPresenterItem()

			#expect(manager.currentItemName == "First Song")

			// Change current item - observation should trigger update
			mock.currentItemName = "Second Song"
			RunLoop.main.run(until: Date())

			#expect(manager.currentItemName == "Second Song")
		}
	}

	@Test
	func trackProPresenterItemClearsNameAndIdentityWhenNil() {
		let mock = ProPresenterClientMock(baseURL: URL(string: "http://localhost:50001")!)
		mock.currentItemName = nil

		withDependencies {
			$0.proPresenter = ProPresenterDependency(
				client: { ProPresenterClient(mock) },
			)
		} operation: {
			let manager = RecordingManager()
			manager.currentItemName = "Previous Item"

			manager.trackProPresenterItem()

			#expect(manager.currentItemName == "")
			#expect(manager.currentItemID == nil)
		}
	}

	@Test
	func trackProPresenterItemUsesIdentityWhenNamesMatch() {
		let mock = ProPresenterClientMock(baseURL: URL(string: "http://localhost:50001")!)
		mock.currentItemName = "Repeated Song"

		withDependencies {
			$0.proPresenter = ProPresenterDependency(
				client: { ProPresenterClient(mock) },
			)
		} operation: {
			let manager = RecordingManager()
			manager.trackProPresenterItem()
			let firstID = manager.currentItemID

			mock.currentItemID = UUID()
			RunLoop.main.run(until: Date())

			#expect(manager.currentItemName == "Repeated Song")
			#expect(manager.currentItemID != firstID)
		}
	}

	@Test
	func chopOnItemControlsSegmentIdentity() {
		$configuration.withLock {
			$0.proPresenter.chopOnItem = false
		}
		let mock = ProPresenterClientMock(baseURL: URL(string: "http://localhost:50001")!)
		mock.currentItemName = "Song"

		withDependencies {
			$0.proPresenter = ProPresenterDependency(
				client: { ProPresenterClient(mock) },
			)
		} operation: {
			let manager = RecordingManager()
			manager.trackProPresenterItem()

			#expect(manager.currentItemID == mock.currentItemID)
			#expect(manager.choppingItemID == nil)

			$configuration.withLock {
				$0.proPresenter.chopOnItem = true
			}
			#expect(manager.choppingItemID == mock.currentItemID)
		}
	}
}

private actor RecorderCommandTarget {}

private enum RecorderCommandEvent: Equatable, Sendable {
	case update(Int)
	case chop
	case stop
}

private actor RecordingManagerTestGate {
	private var isOpen = false
	private var waiters: [CheckedContinuation<Void, Never>] = []

	func wait() async {
		guard !isOpen else { return }
		await withCheckedContinuation { continuation in
			waiters.append(continuation)
		}
	}

	func open() {
		guard !isOpen else { return }
		isOpen = true
		let waiters = self.waiters
		self.waiters.removeAll()
		for waiter in waiters {
			waiter.resume()
		}
	}
}
