import Foundation

/// Adapter: `SchedulerPort` backed by Swift concurrency.
@MainActor
final class TaskScheduler: SchedulerPort {
    func schedule(after delay: Duration, _ work: @escaping @MainActor () -> Void) -> () -> Void {
        let task = Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            work()
        }
        return { task.cancel() }
    }
}
