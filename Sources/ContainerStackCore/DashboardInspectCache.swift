import Foundation

public actor DashboardInspectCache {
    public typealias Inspect = @Sendable (DashboardTarget) async throws -> Int64?

    public enum State: Equatable, Sendable {
        case unattempted
        case transportFailed
        case answered(DashboardMemory.Size)
    }

    private struct Entry {
        let id = UUID()
        var state: State
        var task: Task<State?, Never>?
    }

    private let inspect: Inspect
    private var runtime: String?
    private var visible = false
    private var targets: Set<DashboardVM> = []
    private var entries: [DashboardVM: Entry] = [:]
    private var retiring: [DashboardVM: Task<State?, Never>] = [:]

    public init(inspect: @escaping Inspect) {
        self.inspect = inspect
    }

    public func configure(runtime: String?, visible: Bool, targets: Set<DashboardVM>) {
        if self.runtime != runtime { invalidateAll() }
        self.runtime = runtime
        self.visible = visible
        self.targets = targets
        invalidate(Set(entries.keys.filter { !targets.contains($0) }))
        if !visible {
            for vm in entries.keys { cancelInspect(for: vm) }
        }
    }

    public func invalidate(_ targets: Set<DashboardVM>) {
        for vm in targets {
            cancelInspect(for: vm)
            entries[vm] = nil
        }
    }

    public func invalidateAll() {
        invalidate(Set(entries.keys))
    }

    public func state(for vm: DashboardVM) -> State {
        entries[vm]?.state ?? .unattempted
    }

    public func size(for vm: DashboardVM) async -> DashboardMemory.Size? {
        guard visible, let runtime, targets.contains(vm), !Task.isCancelled else { return nil }
        while let task = retiring[vm] {
            _ = await task.value
            retire(vm, task: task)
            guard visible, self.runtime == runtime, targets.contains(vm), !Task.isCancelled else { return nil }
        }
        let state = state(for: vm)
        if case .answered(let size) = state { return size }
        let entry = entries[vm]?.task == nil ? startInspect(for: vm, state: state) : entries[vm]
        guard let entry, let task = entry.task else { return nil }
        let result = await task.value
        guard visible, entries[vm]?.id == entry.id, !Task.isCancelled else { return nil }
        switch result {
        case .answered(let size): return size
        case .transportFailed: return .unknown
        default: return nil
        }
    }

    private func startInspect(for vm: DashboardVM, state: State) -> Entry {
        var entry = Entry(state: state)
        let id = entry.id
        entry.task = Task { [inspect] in
            let outcome = await Self.read(vm.target, inspect: inspect)
            guard entries[vm]?.id == id, !Task.isCancelled else { return nil }
            entries[vm]?.task = nil
            if let outcome { entries[vm]?.state = outcome }
            return outcome
        }
        entries[vm] = entry
        return entry
    }

    private static func read(_ target: DashboardTarget, inspect: Inspect) async -> State? {
        do {
            try Task.checkCancellation()
            return .answered(.init(limit: try await inspect(target)))
        } catch is CancellationError {
            return nil
        } catch is DashboardInspectError {
            return nil
        } catch let error as DockerAPIError {
            switch error {
            case .httpStatus, .invalidResponseBody: return .answered(.unknown)
            default: return .transportFailed
            }
        } catch {
            return .transportFailed
        }
    }

    private func cancelInspect(for vm: DashboardVM) {
        guard let entry = entries[vm], let task = entry.task else { return }
        entries[vm] = Entry(state: entry.state)
        retiring[vm] = task
        task.cancel()
        Task {
            _ = await task.value
            retire(vm, task: task)
        }
    }

    private func retire(_ vm: DashboardVM, task: Task<State?, Never>) {
        if retiring[vm] == task { retiring[vm] = nil }
    }
}
