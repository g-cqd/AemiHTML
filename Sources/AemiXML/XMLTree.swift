/// An element and what it holds, read whole by ``XMLTree/init(parsing:options:)``: for documents small enough to hold, such
/// as a test report or a scheme. Comments and processing instructions are dropped; CDATA is text.
public struct XMLTree: Sendable, Equatable {
    public enum Child: Sendable, Equatable {
        case element(XMLTree)
        case text(String)
    }

    public var name: String
    /// Attributes in the order written.
    public var attributes: [(name: String, value: String)]
    public var children: [Child]

    public init(name: String, attributes: [(name: String, value: String)] = [], children: [Child] = []) {
        self.name = name
        self.attributes = attributes
        self.children = children
    }

    /// The root element of `source`.
    public init(parsing source: [UInt8], options: XMLReader.Options = .init()) throws(XMLError) {
        var reader = XMLReader(source, options: options)
        var stack: [XMLTree] = []
        var root: XMLTree?
        while let event = try reader.next() {
            switch event {
                case .startElement(let name, let attributes):
                    stack.append(
                        XMLTree(
                            name: String(decoding: name, as: UTF8.self),
                            attributes: attributes.map { ($0.nameString, $0.valueString) }
                        )
                    )
                case .endElement:
                    guard let element = stack.popLast() else { continue }
                    if stack.isEmpty {
                        root = element
                    } else {
                        stack[stack.count - 1].children.append(.element(element))
                    }
                case .text(let bytes), .cdata(let bytes):
                    guard !stack.isEmpty else { continue }
                    stack[stack.count - 1].appendText(String(decoding: bytes, as: UTF8.self))
                case .declaration, .comment, .processingInstruction:
                    continue
            }
        }
        guard let root else { throw XMLError(.noRoot, at: source.count) }
        self = root
    }

    /// The value of attribute `name`.
    public subscript(attribute name: String) -> String? { attributes.first { $0.name == name }?.value }

    /// The child elements, or those named `name`.
    public func elements(named name: String? = nil) -> [XMLTree] {
        children.compactMap { child in
            guard case .element(let element) = child, name == nil || element.name == name else { return nil }
            return element
        }
    }

    /// The text of the element and its descendants, in order.
    public var text: String {
        children.reduce(into: "") { text, child in
            switch child {
                case .text(let part): text += part
                case .element(let element): text += element.text
            }
        }
    }

    /// The elements at and under this one, in document order, each with its depth below this one.
    public func descendants() -> [(element: XMLTree, depth: Int)] {
        var found: [(XMLTree, Int)] = []
        var pending: [(XMLTree, Int)] = [(self, 0)]
        while let (element, depth) = pending.popLast() {
            found.append((element, depth))
            pending.append(contentsOf: element.elements().reversed().map { ($0, depth + 1) })
        }
        return found
    }

    private mutating func appendText(_ part: String) {
        if case .text(let previous) = children.last {
            children[children.count - 1] = .text(previous + part)
        } else {
            children.append(.text(part))
        }
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name == rhs.name && lhs.children == rhs.children && lhs.attributes.count == rhs.attributes.count
            && zip(lhs.attributes, rhs.attributes).allSatisfy { $0.name == $1.name && $0.value == $1.value }
    }
}
