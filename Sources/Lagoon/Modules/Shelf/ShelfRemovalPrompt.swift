import Foundation
import SwiftUI

/// "Remove from Shelf?": asked in the island once held items have been
/// AirDropped, shared or dragged out. Letting it go by keeps them.
@MainActor
final class ShelfRemovalPrompt: ObservableObject {
    struct Ask: Equatable {
        let ids: Set<UUID>
        /// "IMG_0042.JPG", or "3 items".
        let summary: String
    }

    /// What the Shelf's peek is asking about, while it's asking.
    @Published private(set) var current: Ask?

    private let controller: IslandController
    private let store: ShelfStore
    private var showTask: Task<Void, Never>?
    private var clearTask: Task<Void, Never>?
    private var waiting: Set<UUID> = []

    init(controller: IslandController, store: ShelfStore) {
        self.controller = controller
        self.store = store
        store.onHandOff = { [weak self] in self?.ask($0) }
        controller.onAskEnded = { [weak self] in self?.ended() }
    }

    func remove() {
        guard let current else { return }
        Haptics.tap()
        store.remove(ids: current.ids)
        close()
    }

    func keep() {
        Haptics.tap()
        close()
    }

    /// After the Shelf has had a chance to leave the island with its last item.
    private func close() {
        DispatchQueue.main.async { [controller] in
            MainActor.assumeIsolated { controller.endAsk() }
        }
    }

    private func ask(_ ids: Set<UUID>) {
        waiting.formUnion(ids)
        showTask?.cancel()
        showTask = Task { @MainActor [weak self] in
            // Let the island close first; if it's in use, wait a while for it.
            for _ in 0..<150 {
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard let self, !Task.isCancelled else { return }
                if self.show() { return }
            }
            self?.waiting.removeAll()
        }
    }

    /// True once there is nothing left to wait for.
    private func show() -> Bool {
        // Pinned items are meant to stay.
        let items = store.held.filter { waiting.contains($0.id) && !$0.pinned }
        guard !items.isEmpty else { waiting.removeAll(); return true }
        guard controller.canAsk(.shelf) else { return false }
        let count = items.reduce(0) { n, item in
            if case .files(let refs) = item.content { return n + refs.count }
            return n + 1
        }
        clearTask?.cancel()
        let previous = current
        current = Ask(ids: Set(items.map(\.id)), summary: count == 1 ? items[0].title : "\(count) items")
        guard controller.ask(.shelf) else { current = previous; return false }
        waiting.removeAll()
        return true
    }

    /// Keeps the question up while the island closes over it.
    private func ended() {
        clearTask?.cancel()
        clearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            self?.current = nil
        }
    }
}
