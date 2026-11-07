import Darwin
import Dependencies
import Foundation
import ISORecorderProtocol

public struct ProcessMetricsSampler: Sendable {
	@Dependency(\.continuousClock) private var clock
	public init() {}
	public func samples() -> AsyncStream<ProcessMetrics> {
		let clock = clock
		let (stream, continuation) = AsyncStream<ProcessMetrics>.makeStream(bufferingPolicy: .bufferingNewest(1))
		let task = Task {
			let elapsed = elapsedTime(clock: clock)
			var previous: (cpu: Double, time: Duration)?
			for await _ in clock.timer(interval: .seconds(1)) {
				var usage = rusage()
				guard getrusage(RUSAGE_SELF, &usage) == 0 else { continue }
				let cpu = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
				let now = elapsed()
				let elapsed = previous.map { now - $0.time }
				let wall = elapsed.map { Double($0.components.seconds) + Double($0.components.attoseconds) / 1e18 } ?? 0
				var info = task_vm_info_data_t()
				var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
				let status = withUnsafeMutablePointer(to: &info) {
					$0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
				}
				if status == KERN_SUCCESS {
					continuation.yield(.init(memoryBytes: info.phys_footprint, cpuPercent: ProcessMetrics.cpuPercent(cpuDelta: cpu - (previous?.cpu ?? cpu), wallDelta: wall)))
				}
				previous = (cpu, now)
			}
			continuation.finish()
		}
		continuation.onTermination = { _ in task.cancel() }
		return stream
	}
}
