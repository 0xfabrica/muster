import AppKit
import Testing
@testable import MusterUI

@MainActor
@Test func readerKeepsUnicodeAndHighlightsBothSidesOfLongDiffs() {
    let text = String(repeating: " unchanged 🛠️\n", count: 100) + "-café\n+Málaga"
    let result = SourceText.styled(text, language: "diff")
    #expect(result.string == text)
    for token in ["-café", "+Málaga"] {
        let start = (text as NSString).range(of: token).location
        #expect(result.attribute(.backgroundColor, at: start, effectiveRange: nil) != nil)
    }
}
