internal import AemiKernel

/// AST-based, mXSS-safe HTML5 sanitizer operating directly on ``HTMLDocument``
/// (Heiderich et al., ACM CCS 2011 / NDSS 2017; Bentkowski 2020).
///
/// Parses untrusted HTML through the full WHATWG HTML5 tree builder (``HTMLParser``), walks only
/// allowed HTML-namespace elements and allowlisted attributes, validates URL-bearing attributes
/// against safe schemes, drops foreign SVG/MathML namespaces by default (preventing namespace-confusion
/// mutation XSS), and re-serializes deterministically into ``ByteSink`` with strict entity escaping.
public enum HTMLSanitizer {
    /// Allowlist policy governing which elements, attributes, and URL schemes survive sanitization.
    public struct Policy: Sendable, Hashable {
        public var allowedElements: Set<String>
        public var dropSubtreeElements: Set<String>
        public var globalAttributes: Set<String>
        public var elementAttributes: [String: Set<String>]
        public var allowedURLSchemes: Set<String>
        public var allowDataImages: Bool

        public init(
            allowedElements: Set<String>,
            dropSubtreeElements: Set<String>,
            globalAttributes: Set<String>,
            elementAttributes: [String: Set<String>],
            allowedURLSchemes: Set<String> = ["http", "https", "mailto", "tel"],
            allowDataImages: Bool = false
        ) {
            self.allowedElements = allowedElements
            self.dropSubtreeElements = dropSubtreeElements
            self.globalAttributes = globalAttributes
            self.elementAttributes = elementAttributes
            self.allowedURLSchemes = allowedURLSchemes
            self.allowDataImages = allowDataImages
        }

        /// Safe HTML5 prose/article allowlist (blocks scripts, styles, iframes, forms, SVG/MathML, and event handlers).
        public static let standard = Policy(
            allowedElements: Set(
                "a abbr article aside b bdi bdo blockquote br caption cite code col colgroup data dd del details dfn div dl dt em figcaption figure footer h1 h2 h3 h4 h5 h6 header hr i img ins kbd li main mark nav ol p picture pre q rp rt ruby s samp section small source span strong sub summary sup table tbody td tfoot th thead time tr u ul var wbr"
                    .split(separator: " ").map(String.init)
            ),
            dropSubtreeElements: Set(
                "script style iframe object embed applet noscript template textarea title xmp noembed noframes svg math"
                    .split(separator: " ").map(String.init)
            ),
            globalAttributes: Set(
                "id class title lang dir role tabindex hidden".split(separator: " ").map(String.init)
            ),
            elementAttributes: [
                "a": ["href", "rel", "target", "hreflang", "download"],
                "img": ["src", "srcset", "sizes", "alt", "width", "height", "loading", "decoding"],
                "source": ["src", "srcset", "sizes", "media", "type"],
                "time": ["datetime"],
                "data": ["value"],
                "td": ["colspan", "rowspan", "headers"],
                "th": ["colspan", "rowspan", "scope", "headers"],
                "col": ["span"],
                "colgroup": ["span"],
                "ol": ["start", "reversed", "type"],
                "details": ["open"],
                "blockquote": ["cite"],
                "q": ["cite"],
                "ins": ["cite", "datetime"],
                "del": ["cite", "datetime"]
            ]
        )
    }

    private static let voidElements: Set<String> = Set(
        "area base br col embed hr img input link meta source track wbr".split(separator: " ").map(String.init)
    )
    private static let urlAttributes: Set<String> = ["href", "src", "cite", "action", "formaction"]
    private static let srcsetAttributes: Set<String> = ["srcset"]

    /// Sanitizes an HTML fragment string and returns mXSS-safe serialized HTML.
    public static func sanitize(_ html: String, policy: Policy = .standard) -> String {
        let doc = HTMLParser.parse(Array(html.utf8))
        return sanitize(doc, policy: policy)
    }

    /// Sanitizes an already-parsed ``HTMLDocument`` (extracting its `<body>` children if present,
    /// otherwise its root children) into safe serialized HTML.
    public static func sanitize(_ document: HTMLDocument, policy: Policy = .standard) -> String {
        var sink = ByteSink(capacity: max(64, document.source.count))
        let container = findBody(in: document) ?? document.root
        var child = document.firstChild(container)
        while !child.isNone {
            emitNode(child, in: document, policy: policy, into: &sink)
            child = document.nextSibling(child)
        }
        return String(decoding: sink.finish(), as: UTF8.self)
    }

    private static func findBody(in doc: HTMLDocument) -> HTMLDocument.Node? {
        for node in doc.descendants(of: doc.root) where doc.isElement(node, "body") {
            return node
        }
        return nil
    }

    private static func emitNode(
        _ node: HTMLDocument.Node,
        in doc: HTMLDocument,
        policy: Policy,
        into sink: inout ByteSink
    ) {
        switch doc.kind(node) {
            case .text:
                appendEscapedText(doc.data(node), into: &sink)

            case .element:
                // Reject foreign SVG/MathML namespaces outright to eliminate namespace-confusion mXSS.
                guard doc.namespace(node) == .html else { return }
                let tag = String(decoding: doc.name(node), as: UTF8.self).lowercased()
                if policy.dropSubtreeElements.contains(tag) { return }

                let allowed = policy.allowedElements.contains(tag)
                if allowed {
                    sink.append(60)  // '<'
                    appendString(tag, into: &sink)
                    for attr in doc.attributes(of: node) where attr.namespace == 0 {
                        let attrName = String(decoding: attr.name, as: UTF8.self).lowercased()
                        guard isAllowedAttribute(attrName, on: tag, policy: policy) else { continue }
                        let value = String(decoding: attr.value, as: UTF8.self)
                        if urlAttributes.contains(attrName), !isSafeURL(value, policy: policy) {
                            continue
                        }
                        if srcsetAttributes.contains(attrName), !isSafeSrcset(value, policy: policy) {
                            continue
                        }
                        sink.append(32)  // ' '
                        appendString(attrName, into: &sink)
                        sink.append("=\"")
                        appendEscapedAttr(attr.value, into: &sink)
                        sink.append(34)  // '"'
                    }
                    sink.append(62)  // '>'
                    if voidElements.contains(tag) { return }
                }

                var child = doc.firstChild(node)
                while !child.isNone {
                    emitNode(child, in: doc, policy: policy, into: &sink)
                    child = doc.nextSibling(child)
                }

                if allowed {
                    sink.append("</")
                    appendString(tag, into: &sink)
                    sink.append(62)
                }

            case .document, .templateContents:
                var child = doc.firstChild(node)
                while !child.isNone {
                    emitNode(child, in: doc, policy: policy, into: &sink)
                    child = doc.nextSibling(child)
                }

            case .comment, .doctype, .processingInstruction:
                return
        }
    }

    private static func isAllowedAttribute(_ name: String, on tag: String, policy: Policy) -> Bool {
        if name.hasPrefix("on") { return false }
        if policy.globalAttributes.contains(name) { return true }
        if name.hasPrefix("aria-") { return true }
        if let perTag = policy.elementAttributes[tag], perTag.contains(name) { return true }
        return false
    }

    private static func isSafeURL(_ raw: String, policy: Policy) -> Bool {
        // Strip ASCII control characters and leading/trailing whitespace (browsers ignore C0/tab/newline in schemes).
        var cleaned = ""
        for scalar in raw.unicodeScalars {
            if scalar.value <= 0x20 || scalar.value == 0x7F { continue }
            cleaned.unicodeScalars.append(scalar)
        }
        guard !cleaned.isEmpty else { return true }
        // Reject protocol-relative (`//`, `/\`, `\\`) and leading-backslash URLs (WHATWG URL normalizes `\` to `/`).
        if cleaned.hasPrefix("\\") || cleaned.hasPrefix("//") || cleaned.hasPrefix("/\\") {
            return false
        }
        if cleaned.hasPrefix("#") || cleaned.hasPrefix("/") {
            return true
        }
        // Check whether a scheme precedes any '/', '\', '?', or '#'.
        for (idx, ch) in cleaned.enumerated() {
            if ch == "/" || ch == "\\" || ch == "?" || ch == "#" {
                return idx > 0  // relative path without scheme
            }
            if ch == ":" {
                guard idx <= 256 else { return false }
                let scheme = String(cleaned.prefix(idx)).lowercased()
                if policy.allowedURLSchemes.contains(scheme) { return true }
                if scheme == "data", policy.allowDataImages {
                    let rest = cleaned.dropFirst(idx + 1).lowercased()
                    return rest.hasPrefix("image/png;") || rest.hasPrefix("image/jpeg;")
                        || rest.hasPrefix("image/webp;") || rest.hasPrefix("image/gif;")
                }
                return false
            }
        }
        return true
    }

    /// Validates every candidate URL in an HTML `srcset` attribute (WHATWG HTML5 §4.8.4.3.7).
    /// Fails closed if any candidate has an unsafe scheme or malformed descriptor.
    private static func isSafeSrcset(_ raw: String, policy: Policy) -> Bool {
        let bytes = Array(raw.utf8)
        var i = 0
        let n = bytes.count
        var sawCandidate = false

        func isHTMLSpace(_ b: UInt8) -> Bool {
            b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0C || b == 0x0D
        }

        while i < n {
            // Skip leading ASCII whitespace and empty comma separators.
            while i < n, isHTMLSpace(bytes[i]) || bytes[i] == 0x2C { i += 1 }
            if i >= n { break }

            // Collect URL up to ASCII whitespace (or trailing comma without descriptor).
            let urlStart = i
            while i < n, !isHTMLSpace(bytes[i]) { i += 1 }
            var urlEnd = i
            // Trailing commas belong to separator list only when no descriptor follows.
            var hadTrailingComma = false
            while urlEnd > urlStart, bytes[urlEnd - 1] == 0x2C {
                urlEnd -= 1
                hadTrailingComma = true
            }
            let url = String(decoding: bytes[urlStart ..< urlEnd], as: UTF8.self)
            guard !url.isEmpty, isSafeURL(url, policy: policy) else { return false }
            sawCandidate = true

            if hadTrailingComma { continue }

            // Skip optional descriptor up to the next top-level comma (respecting parentheses per WHATWG §4.8.4.3.7).
            var inParens = false
            while i < n {
                let b = bytes[i]
                i += 1
                if b == 0x28 {  // '('
                    inParens = true
                } else if b == 0x29 {  // ')'
                    inParens = false
                } else if b == 0x2C, !inParens {  // ','
                    break
                }
            }
        }
        return sawCandidate
    }

    private static func appendString(_ string: String, into sink: inout ByteSink) {
        var copy = string
        copy.withUTF8 { buf in unsafe sink.append(buf) }
    }

    private static func appendEscapedText(_ bytes: ArraySlice<UInt8>, into sink: inout ByteSink) {
        bytes.withUnsafeBufferPointer { buf in
            sink.appendEscapedHTMLText(buf)
        }
    }

    private static func appendEscapedAttr(_ bytes: ArraySlice<UInt8>, into sink: inout ByteSink) {
        bytes.withUnsafeBufferPointer { buf in
            sink.appendEscapedHTMLAttribute(buf)
        }
    }
}
