import LeafKit
import NIOCore
import Synchronization

/// Synchronizes access to LeafKit's non-Sendable default cache, including its enabled flag.
final class LockedLeafCache: LeafCache, Sendable {
    private let storage: Mutex<DefaultLeafCache>

    init(enabled: Bool) {
        let cache = DefaultLeafCache()
        cache.isEnabled = enabled
        self.storage = Mutex(cache)
    }

    var isEnabled: Bool {
        get { self.storage.withLock { $0.isEnabled } }
        set { self.storage.withLock { $0.isEnabled = newValue } }
    }

    var count: Int { self.storage.withLock { $0.count } }

    func insert(_ document: LeafAST, on loop: any EventLoop, replace: Bool) -> EventLoopFuture<LeafAST> {
        self.storage.withLock { $0.insert(document, on: loop, replace: replace) }
    }

    func retrieve(documentName: String, on loop: any EventLoop) -> EventLoopFuture<LeafAST?> {
        self.storage.withLock { $0.retrieve(documentName: documentName, on: loop) }
    }

    func remove(_ documentName: String, on loop: any EventLoop) -> EventLoopFuture<Bool?> {
        self.storage.withLock { $0.remove(documentName, on: loop) }
    }
}
