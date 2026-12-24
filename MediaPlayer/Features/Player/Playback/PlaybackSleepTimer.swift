import Combine
import Foundation

@MainActor
final class PlaybackSleepTimer: ObservableObject {
    @Published private(set) var deadline: Date?
    private var task: Task<Void, Never>?

    func schedule(seconds: TimeInterval, onExpiry: @escaping @MainActor () -> Void) {
        cancel()
        guard seconds.isFinite, seconds > 0 else { return }
        deadline = Date().addingTimeInterval(seconds)
        task = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(seconds), clock: .continuous)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            deadline = nil
            task = nil
            onExpiry()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        deadline = nil
    }
}
