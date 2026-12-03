public import LeafKit
public import Vapor

extension LeafContext {
    /// The Vapor application when the renderer was scoped to one.
    public var application: Application? {
        self.userInfo["application"] as? Application
    }

    /// The Vapor request when the renderer was scoped to one.
    public var request: Request? {
        self.userInfo["request"] as? Request
    }
}
