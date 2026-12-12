internal import AemiKernel
internal import AemiKernels

/// WHATWG HTML5 §13.2.5.17–13.2.5.32 raw-text & script-data escaping helpers accelerated by
/// `AemiKernels.firstIndexOfByte` (vectorized jump directly to `<`).
public enum HTMLScriptEscape {
    /// Escapes `<!--`, `<script`, and `</script` (ASCII case-insensitive) inside inline JS.
    public static func escapeScript(_ source: String) -> String {
        escapeRawText(source, extraCapacity: 16) { bytes, i, sink in
            if matchesASCII(bytes, at: i, pattern: [60, 47, 115, 99, 114, 105, 112, 116]) {
                sink.append("\\u003C\\/")
                appendSlice(bytes, range: (i + 2) ..< (i + 8), into: &sink)
                return 8
            }
            if matchesASCII(bytes, at: i, pattern: [60, 115, 99, 114, 105, 112, 116]) {
                sink.append("\\u003C")
                appendSlice(bytes, range: (i + 1) ..< (i + 7), into: &sink)
                return 7
            }
            if matchesASCII(bytes, at: i, pattern: [60, 33, 45, 45]) {
                sink.append("\\u003C!--")
                return 4
            }
            return 0
        }
    }

    /// Escapes `</style` (ASCII case-insensitive) inside inline `<style>` raw text.
    public static func escapeStyle(_ css: String) -> String {
        escapeRawText(css, extraCapacity: 8) { bytes, i, sink in
            if matchesASCII(bytes, at: i, pattern: [60, 47, 115, 116, 121, 108, 101]) {
                sink.append("<\\/")
                appendSlice(bytes, range: (i + 2) ..< (i + 7), into: &sink)
                return 7
            }
            return 0
        }
    }

    private static func appendSlice(_ bytes: [UInt8], range: Range<Int>, into sink: inout ByteSink) {
        bytes[range].withUnsafeBufferPointer { buf in unsafe sink.append(buf) }
    }

    private static func escapeRawText(
        _ source: String,
        extraCapacity: Int,
        handleTag: ([UInt8], Int, inout ByteSink) -> Int
    ) -> String {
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
                let consumed = handleTag(bytes, i, &sink)
                if consumed > 0 {
                    i += consumed
                } else {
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
