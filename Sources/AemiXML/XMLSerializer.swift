internal import AemiKernel

/// Compact, canonical UTF-8 XML serializer for ``XMLTree`` backed by `AemiKernel.ByteSink`.
public enum XMLSerializer {
    /// Serializes `tree` into compact XML bytes.
    public static func serializeToBytes(_ tree: XMLTree) -> [UInt8] {
        var sink = ByteSink(capacity: 256)
        emit(tree, into: &sink)
        return sink.finish()
    }

    /// Serializes `tree` into a compact XML string.
    public static func serialize(_ tree: XMLTree) -> String {
        String(decoding: serializeToBytes(tree), as: UTF8.self)
    }

    private static func emit(_ node: XMLTree, into sink: inout ByteSink) {
        sink.append(60)  // '<'
        appendString(node.name, into: &sink)
        for (name, value) in node.attributes {
            sink.append(32)  // ' '
            appendString(name, into: &sink)
            sink.append("=\"")
            appendEscapedAttr(value, into: &sink)
            sink.append(34)  // '"'
        }
        if node.children.isEmpty {
            sink.append("/>")
            return
        }
        sink.append(62)  // '>'
        for child in node.children {
            switch child {
                case .element(let sub):
                    emit(sub, into: &sink)
                case .text(let text):
                    appendEscapedText(text, into: &sink)
            }
        }
        sink.append("</")
        appendString(node.name, into: &sink)
        sink.append(62)  // '>'
    }

    private static func appendString(_ string: String, into sink: inout ByteSink) {
        var copy = string
        copy.withUTF8 { buf in unsafe sink.append(buf) }
    }

    private static func appendEscapedText(_ text: String, into sink: inout ByteSink) {
        sink.appendEscapedHTMLText(text)
    }

    private static func appendEscapedAttr(_ value: String, into sink: inout ByteSink) {
        sink.appendEscapedHTMLAttribute(value)
    }
}
