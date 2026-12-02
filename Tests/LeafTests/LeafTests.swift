#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

import HTTPTypes
import LeafKit
import NIOCore
import NIOPosix
import RoutingKit
import Testing
import Vapor
import VaporTesting

@testable import Leaf

@Suite("Leaf tests")
struct LeafTests {
    #if !os(Android)
    @Test("application")
    func application() async throws {
        let leaf = LeafViewRenderer(environment: .testing, configuration: .init(rootDirectory: templateFolder))
        try await withApp(services: .init(viewRenderer: .provided(leaf))) { app in
            let renderer = app.viewRenderer
            app.get("test-file") { req in
                try await renderer.for(req).render("foo", ["foo": "bar"])
            }

            try await app.testing { client in
                let response = try await client.get("/test-file")
                #expect(response.status == .ok)
                #expect(response.headers.contentType == .html)
                let body = try await response.body.requireString()
                #expect(body.contains("test: bar"))
            }
        }
    }

    @Test("sandboxing")
    func sandboxing() async throws {
        let leaf = LeafViewRenderer(
            environment: .testing,
            sources: .singleSource(NIOLeafFiles(
                fileio: NonBlockingFileIO(threadPool: .singleton),
                sandboxDirectory: projectFolder,
                viewDirectory: templateFolder
            ))
        )
        try await withApp(services: .init(viewRenderer: .provided(leaf))) { app in
            let renderer = app.viewRenderer
            app.get("hello") { req in
                try await renderer.for(req).render("hello")
            }
            app.get("allowed") { req in
                try await renderer.for(req).render("../hello")
            }
            app.get("sandboxed") { req in
                try await renderer.for(req).render("../../../../hello")
            }

            try await app.testing { client in
                let hello = try await client.get("/hello")
                #expect(hello.status == .ok)
                #expect(hello.headers.contentType == .html)
                try #expect(await hello.body.requireString() == "Hello, world!\n")

                let allowed = try await client.get("/allowed")
                #expect(allowed.status == .internalServerError)
                let allowedBody = try await allowed.body.requireString()
                #expect(allowedBody.contains("No template found"))

                let sandboxed = try await client.get("/sandboxed")
                #expect(sandboxed.status == .internalServerError)
                let sandboxedBody = try await sandboxed.body.requireString()
                #expect(sandboxedBody.contains("Attempted to escape sandbox"))
            }
        }
    }
    #endif

    @Test("context request")
    func contextRequest() async throws {
        let leaf = LeafViewRenderer(
            environment: .testing,
            sources: .singleSource(TestFiles(template: "Hello #(name) @ #source()")),
            tags: ["source": SourceTag()]
        )
        try await withApp(services: .init(viewRenderer: .provided(leaf))) { app in
            let renderer = app.viewRenderer
            app.get("test-file") { req in
                try await renderer.for(req).render("foo", ["name": "vapor"])
            }
            app.get("test-file-with-application-renderer") { _ in
                try await renderer.render("foo", ["name": "World"])
            }

            try await app.testing { client in
                async let requestRender = client.get("/test-file")
                async let applicationRender = client.get("/test-file-with-application-renderer")
                let (scoped, unscoped) = try await (requestRender, applicationRender)
                #expect(scoped.status == .ok)
                #expect(scoped.headers.contentType == .html)
                try #expect(await scoped.body.requireString() == "Hello vapor @ /test-file")

                #expect(unscoped.status == .ok)
                #expect(unscoped.headers.contentType == .html)
                try #expect(await unscoped.body.requireString() == "Hello World @ application")
                #expect(leaf.cache.count == 1)
            }
        }
    }

    @Test("context userInfo")
    func contextUserInfo() async throws {
        struct CustomTag: LeafTag, Sendable {
            func render(_ ctx: LeafContext) throws -> LeafData {
                .string(ctx.userInfo["info"] as? String ?? "")
            }
        }

        struct ApplicationTag: LeafTag, Sendable {
            func render(_ ctx: LeafContext) throws -> LeafData {
                .string(ctx.application != nil ? "non-nil app" : "nil app")
            }
        }

        let leaf = LeafViewRenderer(
            environment: .testing,
            sources: .singleSource(TestFiles(template: "Hello #custom()! @ #source() app nil? #application()")),
            tags: ["custom": CustomTag(), "source": SourceTag(), "application": ApplicationTag()],
            userInfo: ["info": "World"]
        )
        try await withApp(services: .init(viewRenderer: .provided(leaf))) { app in
            let renderer = leaf.for(app)
            app.get("test-file") { req in
                try await renderer.for(req).render("foo")
            }
            app.get("test-file-with-application-renderer") { _ in
                try await renderer.render("foo")
            }

            try await app.testing { client in
                let scoped = try await client.get("/test-file")
                #expect(scoped.status == .ok)
                #expect(scoped.headers.contentType == .html)
                try #expect(await scoped.body.requireString() == "Hello World! @ /test-file app nil? non-nil app")

                let unscoped = try await client.get("/test-file-with-application-renderer")
                #expect(unscoped.status == .ok)
                #expect(unscoped.headers.contentType == .html)
                try #expect(await unscoped.body.requireString() == "Hello World! @ application app nil? non-nil app")
            }
        }
    }

    @Test("LeafCache is disabled in development")
    func leafCacheDisabledInDevelopment() async throws {
        let renderer = LeafViewRenderer(
            environment: .development,
            sources: .singleSource(TestFiles(template: "Hello!"))
        )
        _ = try await renderer.render("foo")
        #expect(!renderer.cache.isEnabled)
        #expect(renderer.cache.count == 0)
    }

    @Test("LeafCache is enabled in production")
    func leafCacheEnabledInProduction() async throws {
        let renderer = LeafViewRenderer(
            environment: .production,
            sources: .singleSource(TestFiles(template: "Hello!"))
        )
        _ = try await renderer.render("foo")
        #expect(renderer.cache.isEnabled)
        #expect(renderer.cache.count == 1)
    }

    @Test("LeafRenderer with Encodable context")
    func leafRendererWithEncodableContext() async throws {
        struct NotHTML: ResponseEncodable {
            var data: ByteBuffer

            func encodeResponse(for request: Request) async throws -> Response {
                .init(
                    headers: [.contentType: "application/not-html"],
                    body: .init(data: Data(self.data.readableBytesView))
                )
            }
        }

        struct Foo: Encodable {
            var name: String
        }

        let leaf = LeafViewRenderer(
            environment: .testing,
            sources: .singleSource(TestFiles(template: "Hello #(name)!"))
        )
        try await withApp(services: .init(viewRenderer: .provided(leaf))) { app in
            app.get("foo") { _ in
                let data = try await leaf.render(path: "foo", context: Foo(name: "World"))
                return NotHTML(data: data)
            }

            try await app.testing { client in
                let response = try await client.get("/foo")
                #expect(response.status == .ok)
                #expect(response.headers[.contentType] == "application/not-html")
                try #expect(await response.body.requireString() == "Hello World!")
            }
        }
    }

    @Test("no fatalError() when attempting to use array as context")
    func noFatalErrorWhenAttemptingToUseArrayAsContext() async throws {
        struct MyModel: Content {
            let name: String
        }

        let leaf = LeafViewRenderer(
            environment: .testing,
            sources: .singleSource(TestFiles(template: "Hello #(name)!"))
        )
        try await withApp(services: .init(viewRenderer: .provided(leaf))) { app in
            let renderer = app.viewRenderer
            app.get("noCrash") { req -> View in
                let myModel1 = MyModel(name: "Alice")
                let myModel2 = MyModel(name: "Alice")
                let context = [myModel1, myModel2]
                return try await renderer.for(req).render("foo", context)
            }

            try await app.testing { client in
                let response = try await client.get("/noCrash")
                #expect(response.status == .internalServerError)
            }
        }
    }

    // Test for GH Issue #197
    @Test("no fatalError() when attempting to use array with nil")
    func noFatalErrorWhenAttemptingToUseArrayWithNil() async throws {
        struct ArrayWithNils: Content {
            let value: [UUID?]
        }

        let id1 = UUID()
        let id2 = UUID()
        let leaf = LeafViewRenderer(
            environment: .testing,
            sources: .singleSource(TestFiles(template: "#(value)"))
        )
        try await withApp(services: .init(viewRenderer: .provided(leaf))) { app in
            let renderer = app.viewRenderer
            app.get("noCrash") { req -> View in
                let context = ArrayWithNils(value: [id1, nil, id2, nil])
                return try await renderer.for(req).render("foo", context)
            }

            try await app.testing { client in
                let response = try await client.get("/noCrash")
                #expect(response.status == .ok)
                try #expect(await response.body.requireString() == "[&quot;\(id1)&quot;, &quot;\(id2)&quot;]")
            }
        }
    }

    private struct SourceTag: LeafTag, Sendable {
        func render(_ ctx: LeafContext) throws -> LeafData {
            .string(ctx.request?.url.path ?? "application")
        }
    }
}

/// An in-memory source for tests that render the "foo" template.
struct TestFiles: LeafSource, Sendable {
    let template: String

    func file(template name: String, escape: Bool, on eventLoop: any EventLoop) -> EventLoopFuture<ByteBuffer> {
        guard name == "foo" else {
            return eventLoop.makeFailedFuture(LeafError(.noTemplateExists(name)))
        }
        return eventLoop.makeSucceededFuture(ByteBuffer(string: self.template))
    }
}

private var templateFolder: String {
    URL(fileURLWithPath: #filePath, isDirectory: false)
        .deletingLastPathComponent()
        .appendingPathComponent("Views", isDirectory: true)
        .path
}

private var projectFolder: String {
    URL(fileURLWithPath: #filePath, isDirectory: false)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .path
}
