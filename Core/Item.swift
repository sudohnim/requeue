import Foundation

public enum Kind: String, Sendable {
    case text, code, link, color, image, file
}

public struct Item: Equatable, Sendable {
    public var id: Int64
    public var uuid: String
    public var kind: Kind
    public var title: String
    public var body: String
    public var app: String
    public var created: Date
    public var group: Int64?
    public var blob: String?
    public var width: Int
    public var height: Int
}

public struct Group: Equatable, Sendable {
    public var id: Int64
    public var name: String
    public var color: String
    /// The items of this group are on all Macs of the account.
    public var syncs = false
}

public enum Filter: Equatable, Sendable {
    case all
    case group(Int64)
}

/// One copy, before the store accepts it.
public struct Clip: Sendable {
    public var kind: Kind
    public var body: String
    public var app: String
    public var rich: Data?
    public var richType: String?
    public var image: Data?

    public init(
        kind: Kind, body: String, app: String, rich: Data? = nil, richType: String? = nil,
        image: Data? = nil
    ) {
        self.kind = kind
        self.body = body
        self.app = app
        self.rich = rich
        self.richType = richType
        self.image = image
    }

    public static func text(_ s: String, app: String) -> Clip {
        Clip(kind: classify(s), body: s, app: app)
    }
}
