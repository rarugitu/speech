import Foundation

/// Escapes user text so that a Markdown (CommonMark) reader shows it literally.
///
/// Works on Unicode scalars, as Markdown readers do: in Swift "*" followed by a
/// combining mark is one `Character` that isn't equal to "*".
enum MarkdownEscaper {
    /// Text for a "# " heading, which is always a single line.
    static func heading(_ title: String) -> String {
        let text = lines(of: title).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        // A last word made only of "#" would be dropped as the heading's closing mark.
        let lastWord = text.split(whereSeparator: { $0 == " " || $0 == "\t" }).last ?? ""
        guard !lastWord.isEmpty, lastWord.allSatisfy({ $0 == "#" }) else { return inline(text) }
        return inline(String(text.dropLast(lastWord.count))) + "\\" + lastWord
    }

    /// A stretch of text. Typed line breaks stay line breaks, an empty line starts a new paragraph.
    /// - Parameter afterPrefix: something (the timestamp) precedes the text on its first line,
    ///   so that line can't start a list or a heading.
    static func text(_ text: String, afterPrefix: Bool) -> String {
        // Indentation is never shown, but would make a code block after an empty line.
        let source = lines(of: text).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t")) }
        var result = ""
        for (i, line) in source.enumerated() {
            if i > 0 {
                // Two spaces at the end of a line make the break visible in the rendered text.
                result += (line.isEmpty || source[i - 1].isEmpty) ? "\n" : "  \n"
            }
            result += (i == 0 && afterPrefix) ? inline(line) : lineStart(line)
        }
        return result
    }

    /// Characters that have a meaning anywhere in a line.
    private static func inline(_ line: String) -> String {
        let scalars = Array(line.unicodeScalars)
        var out = String.UnicodeScalarView()
        for (i, scalar) in scalars.enumerated() {
            switch scalar {
            // "~" is for code fences, and for strikethrough in many readers.
            case "\\", "*", "_", "`", "[", "]", "<", "~": out.append("\\")
            case "&" where startsEntity(scalars[(i + 1)...]): out.append("\\")
            default: break
            }
            out.append(scalar)
        }
        return String(out)
    }

    /// Like `inline`, plus what has a meaning only at the start of a line.
    private static func lineStart(_ line: String) -> String {
        let scalars = line.unicodeScalars
        guard let first = scalars.first else { return "" }
        switch first {
        // "-" and "=" also turn the line above into a heading ("---", "===").
        case "#", "-", "+", ">", "=": return "\\" + inline(line)
        default: break
        }
        // "12. rocznica" and "1) punkt" would become numbered lists; "3.5 procent" wouldn't.
        let digits = scalars.prefix { ("0"..."9").contains($0) }
        let rest = scalars[digits.endIndex...]
        guard !digits.isEmpty, let mark = rest.first, mark == "." || mark == ")" else { return inline(line) }
        let afterMark = rest.dropFirst()
        guard afterMark.isEmpty || afterMark.first == " " || afterMark.first == "\t" else { return inline(line) }
        return String(digits) + "\\" + inline(String(rest))
    }

    /// True for what follows "&" in "&amp;", "&#322;" or "&#x142;". "AT&T" needs no escaping.
    private static func startsEntity(_ rest: ArraySlice<Unicode.Scalar>) -> Bool {
        let body = rest.drop { $0 == "#" }
        let name = body.prefix { $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0)) }
        return !name.isEmpty && body.dropFirst(name.count).first == ";"
    }

    /// Splits at every kind of line break, including the line separator that iOS text fields can insert.
    private static func lines(of text: String) -> [String] {
        var lines = [String.UnicodeScalarView()]
        var previous: Unicode.Scalar?
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\n" where previous == "\r": break
            case "\n", "\r", "\u{0B}", "\u{0C}", "\u{85}", "\u{2028}", "\u{2029}": lines.append(.init())
            default: lines[lines.count - 1].append(scalar)
            }
            previous = scalar
        }
        return lines.map { String($0) }
    }
}
