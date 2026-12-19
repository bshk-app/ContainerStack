import Dispatch

/// Keeps the work and its watchdog on a queue shared only by this test.
final class TimingTestExecutor: TaskExecutor {
    private let queue = DispatchQueue(label: "timing-test")

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.async {
            job.runSynchronously(on: self.asUnownedTaskExecutor())
        }
    }
}
