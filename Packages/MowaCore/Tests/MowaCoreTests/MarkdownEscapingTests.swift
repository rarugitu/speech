import XCTest
@testable import MowaCore

final class MarkdownEscapingTests: XCTestCase {
    /// The rendered stretch, without the header and the final line break.
    private func render(_ text: String, format: ExportFormat = .markdown, timestamps: Bool = false) -> String {
        let doc = TranscriptDocument(title: "T", startedAt: Date(), durationSeconds: 1, segments: [.init(offsetSeconds: 0, text: text)])
        let out = doc.render(format: format, options: .init(includeTimestamps: timestamps))
        let headerLines = format == .markdown ? 4 : 3
        return out.split(separator: "\n", omittingEmptySubsequences: false).dropFirst(headerLines).dropLast().joined(separator: "\n")
    }

    private func titleLine(_ title: String) -> String {
        let doc = TranscriptDocument(title: title, startedAt: Date(), durationSeconds: 1, segments: [])
        return String(doc.render(format: .markdown).prefix { $0 != "\n" })
    }

    func testLineStarts() {
        XCTAssertEqual(render("12. rocznica"), "12\\. rocznica")
        XCTAssertEqual(render("1) punkt"), "1\\) punkt")
        XCTAssertEqual(render("7."), "7\\.")
        XCTAssertEqual(render("# a"), "\\# a")
        XCTAssertEqual(render("- a"), "\\- a")
        XCTAssertEqual(render("+ a"), "\\+ a")
        XCTAssertEqual(render("> a"), "\\> a")
        XCTAssertEqual(render("~~~"), "\\~\\~\\~")
    }

    func testOrdinaryTextIsNotEscaped() {
        for text in ["3.5 procent", "14.03 o 12:30", "2026", "C# i a - b + c > d = 1.", "AT&T & spółka; tak!", "– Dzień dobry (wszystkim)."] {
            XCTAssertEqual(render(text), text)
        }
    }

    func testCharactersWithMeaningAnywhere() {
        XCTAssertEqual(render("a *b* _c_ `d` [e](f) <g> \\h"), "a \\*b\\* \\_c\\_ \\`d\\` \\[e\\](f) \\<g> \\\\h")
        XCTAssertEqual(render("&amp; &#322; &#x142;"), "\\&amp; \\&#322; \\&#x142;")
        // "*" with a combining mark is another Character, but still "*" for a Markdown reader.
        XCTAssertEqual(Array(render("a *\u{301}").unicodeScalars), Array("a \\*\u{301}".unicodeScalars))
    }

    func testTypedLineBreaks() {
        XCTAssertEqual(render("a\nb"), "a  \nb")
        XCTAssertEqual(render("a\r\nb\u{2028}c"), "a  \nb  \nc")
        XCTAssertEqual(render("a \n\n    b"), "a\n\nb")
        XCTAssertEqual(render("a\n  - b\n\t1. c"), "a  \n\\- b  \n1\\. c")
        XCTAssertEqual(render("a\n---\nb\n==="), "a  \n\\---  \nb  \n\\===")
    }

    func testAfterTimestamp() {
        // The first line starts with the timestamp, so only the next ones can become lists.
        XCTAssertEqual(render("12. rocznica\n12. rocznica", timestamps: true), "**[00:00:00]** 12. rocznica  \n12\\. rocznica")
        XCTAssertEqual(render("**a**", timestamps: true), "**[00:00:00]** \\*\\*a\\*\\*")
    }

    func testTitle() {
        XCTAssertEqual(titleLine("12. *rocznica*"), "# 12. \\*rocznica\\*")
        XCTAssertEqual(titleLine("a\nb"), "# a b")
        XCTAssertEqual(titleLine("Kurs C#"), "# Kurs C#")
        XCTAssertEqual(titleLine("Kurs ##"), "# Kurs \\##")
        XCTAssertEqual(titleLine("#"), "# \\#")
    }

    func testPlainTextIsUnchanged() {
        let text = "# *a*\n  - b_c \\ <d>\r\n\r\n1. &amp;"
        XCTAssertEqual(render(text, format: .plainText), text)
    }
}
