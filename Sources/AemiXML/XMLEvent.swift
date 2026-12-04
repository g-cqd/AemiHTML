/// What ``XMLReader`` reads, in document order. Names and markup are slices of the source; text and attribute values are
/// decoded (references replaced, line breaks normalized).
public enum XMLEvent: Sendable, Equatable {
    /// The XML declaration's pseudo-attributes, as written (`version="1.0" encoding="UTF-8"`).
    case declaration(ArraySlice<UInt8>)
    /// An element's start; an empty-element tag (`<a/>`) is a start and an end.
    case startElement(name: ArraySlice<UInt8>, attributes: [XMLAttribute])
    case endElement(name: ArraySlice<UInt8>)
    case text([UInt8])
    case cdata([UInt8])
    case comment(ArraySlice<UInt8>)
    case processingInstruction(target: ArraySlice<UInt8>, data: ArraySlice<UInt8>)
}

/// An attribute: its name as written, its value decoded.
public struct XMLAttribute: Sendable, Equatable {
    public var name: ArraySlice<UInt8>
    public var value: [UInt8]

    public init(name: ArraySlice<UInt8>, value: [UInt8]) {
        self.name = name
        self.value = value
    }

    public var nameString: String { String(decoding: name, as: UTF8.self) }
    public var valueString: String { String(decoding: value, as: UTF8.self) }
}

extension [XMLAttribute] {
    /// The value of the attribute named `name`, decoded, when there is one.
    public func value(_ name: String) -> String? {
        first { $0.name.elementsEqual(name.utf8) }?.valueString
    }
}

/// Where and why a document is not well-formed, or not one ``XMLReader`` reads.
public struct XMLError: Error, Sendable, Equatable, CustomStringConvertible {
    public enum Reason: Sendable, Equatable {
        case expected(String)
        case unterminated(String)
        case mismatchedEndTag(String)
        case unclosedElement(String)
        case duplicateAttribute(String)
        case undefinedEntity(String)
        case unsupportedEncoding(String)
        case textOutsideRoot
        case secondRoot
        case noRoot
        case misplacedDeclaration
        case doctypeNotAllowed
        case tooDeep(Int)
        case tooManyAttributes(Int)
    }

    public let reason: Reason
    /// The byte offset in the source.
    public let offset: Int

    public init(_ reason: Reason, at offset: Int) {
        self.reason = reason
        self.offset = offset
    }

    public var description: String {
        let what: String
        switch reason {
            case .expected(let thing): what = "expected \(thing)"
            case .unterminated(let thing): what = "unterminated \(thing)"
            case .mismatchedEndTag(let name): what = "</\(name)> closes no open element of that name"
            case .unclosedElement(let name): what = "<\(name)> is not closed"
            case .duplicateAttribute(let name): what = "attribute \(name) appears twice"
            case .undefinedEntity(let name): what = "&\(name); is not a predefined entity or a character reference"
            case .unsupportedEncoding(let name): what = "encoding \(name) is not UTF-8"
            case .textOutsideRoot: what = "text outside the root element"
            case .secondRoot: what = "a second root element"
            case .noRoot: what = "no root element"
            case .misplacedDeclaration: what = "an XML declaration not at the start"
            case .doctypeNotAllowed: what = "a document type declaration"
            case .tooDeep(let limit): what = "elements nested deeper than \(limit)"
            case .tooManyAttributes(let limit): what = "more than \(limit) attributes on an element"
        }
        return "XML at byte \(offset): \(what)"
    }
}
