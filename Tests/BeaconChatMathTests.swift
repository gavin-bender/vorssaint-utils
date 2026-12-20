// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

enum BeaconChatMathTests {
    static func run(_ suite: TestSuite) {
        typealias Segment = BeaconChatMath.Segment

        func plain(_ text: String) -> Segment { Segment(kind: .text, text: text, source: text) }
        func check(_ input: String, _ expected: [Segment], _ label: String) {
            let actual = BeaconChatMath.segments(in: input)
            suite.expect(actual == expected, label)
            suite.expect(actual?.map(\.source).joined().utf8.elementsEqual(input.utf8) == true,
                         "\(label): source round-trips byte for byte")
        }

        for input in ["", "Just text 👋", "It costs $5.00 or $10.", "Between $5–$10.", "$ x$ and $y $",
                      "$$   $$", "$$$x$$$", #"\( \) and \[ \]"#, #"\(unfinished"#, #"\[unfinished"#,
                      "$unfinished", "$$unfinished", "$first\nsecond$", "\\(first\r\nsecond\\)"] {
            suite.expect(BeaconChatMath.segments(in: input) == nil, "no complete math in \(input.debugDescription)")
        }

        check(#"Before 👋 \(\alpha+β\), $2x$, \[ y \] and $$z$$!"#, [
            plain("Before 👋 "), Segment(kind: .inline, text: #"\alpha+β"#, source: #"\(\alpha+β\)"#),
            plain(", "), Segment(kind: .inline, text: "2x", source: "$2x$"),
            plain(", "), Segment(kind: .display, text: " y ", source: #"\[ y \]"#),
            plain(" and "), Segment(kind: .display, text: "z", source: "$$z$$"), plain("!")
        ], "all delimiter forms with Unicode and surrounding prose")

        check("\\[\r\na+b\r\n\\]$$\nx+y\n$$", [
            Segment(kind: .display, text: "\r\na+b\r\n", source: "\\[\r\na+b\r\n\\]"),
            Segment(kind: .display, text: "\nx+y\n", source: "$$\nx+y\n$$")
        ], "adjacent multiline displays preserve line endings without empty text segments")

        let escaped = #"\$x\$ \$$y\$$ \\(z\\) \\[w\\] \\"#
        check(escaped + #"\(a\\)b\) $c\$d$ $$e\$$f$$"#, [
            plain(escaped), Segment(kind: .inline, text: #"a\\)b"#, source: #"\(a\\)b\)"#),
            plain(" "), Segment(kind: .inline, text: #"c\$d"#, source: #"$c\$d$"#),
            plain(" "), Segment(kind: .display, text: #"e\$$f"#, source: #"$$e\$$f$$"#)
        ], "backslash parity governs both opening and closing delimiters")

        let currency = "Prices: $5, $10 and $20; compute "
        check(currency + "$2+3$ and $5$.", [
            plain(currency), Segment(kind: .inline, text: "2+3", source: "$2+3$"),
            plain(" and "), Segment(kind: .inline, text: "5", source: "$5$"), plain(".")
        ], "currency does not swallow later dollar math; numbers-only math works")
        check("$5–$10; $x$", [plain("$5–$10; "), Segment(kind: .inline, text: "x", source: "$x$")],
              "a dollar followed by a digit cannot close inline math")
        check(#"\[broken \[x\] $oops $$y$$ $$unfinished"#, [
            plain(#"\[broken "#), Segment(kind: .display, text: "x", source: #"\[x\]"#),
            plain(" $oops "), Segment(kind: .display, text: "y", source: "$$y$$"), plain(" $$unfinished")
        ], "recover from unmatched delimiters and retain an incomplete streamed tail")
        check(#"\($\)word$x$"#, [Segment(kind: .inline, text: "$", source: #"\($\)"#),
                                  plain("word"), Segment(kind: .inline, text: "x", source: "$x$")],
              "a delimiter inside an earlier formula cannot consume one outside it")

        let inlineCode = "`$x$` and ``a ` \\(b\\)\n$$c$$`` and `path\\` "
        check(inlineCode + "$y$", [plain(inlineCode), Segment(kind: .inline, text: "y", source: "$y$")],
              "inline code supports exact-width closing runs and literal backslashes")
        check("\\`not code $x$`", [plain("\\`not code "), Segment(kind: .inline, text: "x", source: "$x$"), plain("`")],
              "a backslash-escaped backtick does not open code")
        check("`unclosed\n\n$x$ `tail", [plain("`unclosed\n\n"),
                                         Segment(kind: .inline, text: "x", source: "$x$"), plain(" `tail")],
              "unmatched backticks stay literal and cannot span a blank line")
        check("$oops `code$` end $x$", [plain("$oops `code$` end "),
                                        Segment(kind: .inline, text: "x", source: "$x$")],
              "math cannot close inside inline code")

        let fences = "  ````swift\r\n$x$\r\n```\r\n\\[y\\]\r\n ````` \t\r\n~~~tex\n$$z$$\n~~~\n"
        let unclosed = "\n```text\n$hidden$"
        check(fences + #"\(visible\)"# + unclosed, [plain(fences),
              Segment(kind: .inline, text: "visible", source: #"\(visible\)"#), plain(unclosed)],
              "fences require a matching marker and sufficient width; unclosed fences protect the tail")
        suite.expect(BeaconChatMath.segments(in: fences + unclosed) == nil, "code-only math does not trigger rendering")

        let longPrefix = String(repeating: #"\[unfinished $5 "#, count: 2_000)
        check(longPrefix + #"\(done\)"#, [plain(longPrefix), Segment(kind: .inline, text: "done", source: #"\(done\)"#)],
              "many unclosed openers do not block a formula at the end")
    }
}
