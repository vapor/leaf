#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

public import LeafKit
import NIOCore
import NIOPosix
public import Vapor

extension Application.ServiceOptionType where Service == any ViewRenderer {
    /// Creates a Leaf view renderer with the given configuration and optional custom sources, tags, and cache.
    ///
    /// Configure sources and tags before rendering.
    /// In development, the template cache is disabled so that edits to templates appear on the next render.
    ///
    /// - Parameters:
    ///   - environment: The environment the application is running in.
    ///   - configuration: The Leaf configuration to use for rendering.
    ///   - sources: The sources to use for locating templates.
    ///   - tags: The custom tags to use during rendering.
    ///   - cache: The cache to use for compiled templates.
    ///   - userInfo: Additional user info to pass to the renderer.
    ///
    /// - Returns: A Leaf view renderer.
    public static func leaf(
        environment: Environment,
        configuration: LeafConfiguration = .init(rootDirectory: DirectoryConfiguration.detect().viewsDirectory),
        sources: LeafSources? = nil,
        tags: [String: any LeafTag & Sendable] = [:],
        cache: (any LeafCache & Sendable)? = nil,
        userInfo: [String: any Sendable] = [:]
    ) -> Self {
        .provided(
            LeafViewRenderer(
                environment: environment,
                configuration: configuration,
                sources: sources,
                tags: tags,
                cache: cache,
                userInfo: userInfo
            )
        )
    }
}

/// Bypass LeafKit's `LeafRenderer` because of Sendable requirements, essentially reimplement it here until the next
/// major version of LeafKit
struct LeafViewRenderer: ViewRenderer {
    private let configuration: LeafConfiguration
    private let sources: LeafSources
    private let tags: [String: any LeafTag & Sendable]
    private let userInfo: [String: any Sendable]
    let cache: any LeafCache & Sendable

    private weak var application: Application?
    private var request: Request?

    /// Creates a renderer with the given configuration and optional custom sources, tags, and cache.
    ///
    /// Configure sources and tags before rendering. In development, the template cache is disabled
    /// so that edits to templates appear on the next render.
    init(
        environment: Environment,
        configuration: LeafConfiguration = .init(rootDirectory: DirectoryConfiguration.detect().viewsDirectory),
        sources: LeafSources? = nil,
        tags: [String: any LeafTag & Sendable] = [:],
        cache: (any LeafCache & Sendable)? = nil,
        userInfo: [String: any Sendable] = [:]
    ) {
        var configuration = configuration
        let rootDirectory = configuration.rootDirectory
        self.configuration = configuration
        self.sources = sources ?? .singleSource(
            NIOLeafFiles(
                fileio: NonBlockingFileIO(threadPool: .singleton),
                sandboxDirectory: rootDirectory,
                viewDirectory: rootDirectory
            )
        )
        self.tags = tags
        self.userInfo = userInfo

        if var cache {
            if environment == .development {
                cache.isEnabled = false
            }
            self.cache = cache
        } else {
            self.cache = LockedLeafCache(enabled: environment != .development)
        }
    }

    /// Scopes the renderer to an application so custom tags can access it via `LeafContext.application`.
    func `for`(_ application: Application) -> Self {
        var renderer = self
        renderer.application = application
        return renderer
    }

    /// Scopes the renderer to a request so custom tags can access it via `LeafContext.request`.
    func `for`(_ request: Request) -> any ViewRenderer {
        var renderer = self
        renderer.request = request
        return renderer
    }

    func render(_ name: String, _ context: some Encodable) async throws -> View {
        let buffer = try await self.render(path: name, context: context)
        return View(data: Data(buffer.readableBytesView))
    }

    /// Renders a template as bytes for callers that construct their own response.
    nonisolated(nonsending) func render(path: String, context: some Encodable) async throws -> ByteBuffer {
        var userInfo: [AnyHashable: Any] = self.userInfo
        if let application = self.application {
            userInfo["application"] = application
        }
        if let request = self.request {
            userInfo["request"] = request
        }

        // Unsafe because `defaultTags` is unsafe, will be fixed in the next version of Leaf
        let tags = unsafe LeafKit.defaultTags.merging(self.tags.mapValues { $0 as any LeafTag }) { _, custom in custom }
        let renderer = LeafRenderer(
            configuration: self.configuration,
            tags: tags,
            cache: self.cache,
            sources: self.sources,
            eventLoop: MultiThreadedEventLoopGroup.singleton.any(),
            userInfo: userInfo
        )
        return try await renderer.render(path: path, context: context).get()
    }
}
