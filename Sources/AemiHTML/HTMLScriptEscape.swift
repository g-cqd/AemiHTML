internal import AemiKernel
internal import AemiKernels

/// WHATWG HTML5 §13.2.5.17–13.2.5.32 raw-text & script-data escaping helpers accelerated by
/// `AemiKernels.firstIndexOfByte` (vectorized jump directly to `<`).
public enum HTMLScriptEscape {
    private struct TagRule {
        let lowerPattern: [UInt8]
        let prefix: StaticString
        let tailOffset: Int
    }

    private static let scriptRules: [TagRule] = [
        TagRule(lowerPattern: [60, 47, 115, 99, 114, 105, 112, 116], prefix: "\\u003C\\/", tailOffset: 2),
        TagRule(lowerPattern: [60, 115, 99, 114, 105, 112, 116], prefix: "\\u003C", tailOffset: 1),
        TagRule(lowerPattern: [60, 33, 45, 45], prefix: "\\u003C!--", tailOffset: 4)
    ]

    private static let styleRules: [TagRule] = [
        TagRule(lowerPattern: [60, 47, 115, 116, 121, 108, 101], prefix: "<\\/", tailOffset: 2)
    ]

    /// Escapes `<!--`, `<script`, and `</script` (ASCII case-insensitive) inside inline JS.
    public static func escapeScript(_ source: String) -> String {
        escapeRawText(source, rules: scriptRules, extraCapacity: 16)
    }

    /// Escapes `</style` (ASCII case-insensitive) inside inline `<style>` raw text.
    public static func escapeStyle(_ css: String) -> String {
        escapeRawText(css, rules: styleRules, extraCapacity: 8)
    }

    private static func escapeRawText(_ source: String, rules: [TagRule], extraCapacity: Int) -> String {
        var copy = source
        let needsEscape: Bool = copy.withUTF8 { buf in
            guard let base = buf.baseAddress, !buf.isEmpty else { return false }
            return unsafe AemiKernels.firstIndexOfByte(base: base, count: buf.count, needle: 60) < buf.count
        }
        guard needsEscape else { return source }

        let bytes = Array(source.utf8)
        var sink = ByteSink(capacity: bytes.count + extraCapacity)
        bytes.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            let n = bytes.count
            var i = 0
            while i < n {
                let hit = unsafe AemiKernels.firstIndexOfByte(base: base.advanced(by: i), count: n - i, needle: 60)
                if hit > 0 {
                    unsafe sink.append(UnsafeBufferPointer(start: base.advanced(by: i), count: hit))
                    i += hit
                }
                guard i < n else { break }
                var matched = false
                for rule in rules where matchesASCII(bytes, at: i, pattern: rule.lowerPattern) {
                    sink.append(rule.prefix)
                    let tailCount = rule.lowerPattern.count - rule.tailOffset
                    if tailCount > 0 {
                        unsafe sink.append(
                            UnsafeBufferPointer(start: base.advanced(by: i + rule.tailOffset), count: tailCount)
                        )
                    }
                    i += rule.lowerPattern.count
                    matched = true
                    break
                }
                if !matched {
                    sink.append(60)
                    i += 1
                }
            }
        }
        return String(decoding: sink.finish(), as: UTF8.self)
    }

    @inline(__always)
    private static func matchesASCII(_ bytes: [UInt8], at offset: Int, pattern lowerPattern: [UInt8]) -> Bool {
        guard offset + lowerPattern.count <= bytes.count else { return false }
        for k in 0 ..< lowerPattern.count {
            let b = bytes[offset + k]
            let lower = (b >= 65 && b <= 90) ? (b &+ 32) : b
            if lower != lowerPattern[k] { return false }
        }
        return true
    }
}
