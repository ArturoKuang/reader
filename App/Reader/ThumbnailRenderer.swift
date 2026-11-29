import AppKit
import PDFKit

/// Renders page thumbnails off the main thread: two at a time, one render per key,
/// into a cache bounded by count and bytes.
@MainActor
final class ThumbnailRenderer {
    static let shared = ThumbnailRenderer()

    /// One caller's interest in a render, used to withdraw it.
    struct Ticket {
        fileprivate let key: String
        fileprivate let id: UUID
    }

    private struct Pending {
        let operation: Operation
        var waiters: [UUID: (NSImage?) -> Void]
    }

    private let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 120
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.reader.Reader.thumbnails"
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        return queue
    }()

    private var pending: [String: Pending] = [:]

    func cachedImage(for key: String) -> NSImage? {
        cache.object(forKey: key as NSString)
    }

    /// Joins the render already running for `key`, or queues `render`.
    /// `completion` runs on the main thread unless the ticket is cancelled first.
    func request(
        key: String,
        cost: Int,
        render: @escaping () -> NSImage?,
        completion: @escaping (NSImage?) -> Void
    ) -> Ticket {
        let ticket = Ticket(key: key, id: UUID())
        if pending[key] != nil {
            pending[key]?.waiters[ticket.id] = completion
            return ticket
        }
        let operation = BlockOperation {
            let image = autoreleasepool { render() }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    ThumbnailRenderer.shared.finish(key: key, cost: cost, image: image)
                }
            }
        }
        pending[key] = Pending(operation: operation, waiters: [ticket.id: completion])
        queue.addOperation(operation)
        return ticket
    }

    /// Drops one caller. A render nobody waits for is removed if it has not started.
    func cancel(_ ticket: Ticket) {
        guard pending[ticket.key]?.waiters.removeValue(forKey: ticket.id) != nil,
              let entry = pending[ticket.key], entry.waiters.isEmpty, !entry.operation.isExecuting else { return }
        entry.operation.cancel()
        pending[ticket.key] = nil
    }

    private func finish(key: String, cost: Int, image: NSImage?) {
        if let image { cache.setObject(image, forKey: key as NSString, cost: cost) }
        guard let entry = pending.removeValue(forKey: key) else { return }
        for waiter in entry.waiters.values {
            waiter(image)
        }
    }
}
