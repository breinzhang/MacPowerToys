import Foundation

public enum DictationPolishValidator {
    public static func accepts(original: String, content: String, finishReason: String?) -> Bool {
        guard finishReason == nil || finishReason == "stop",
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let source = normalized(original)
        return !source.isEmpty && source.utf8.elementsEqual(normalized(content).utf8)
    }

    private static func normalized(_ text: String) -> String {
        let characters = Array(text)
        var result = ""
        func identifier(_ c: Character) -> Bool {
            c.isASCII && (c.isLetter || c.isNumber || c == "_")
        }
        for (i, c) in characters.enumerated() {
            let before = i > 0 ? characters[i - 1] : " "
            let after = i + 1 < characters.count ? characters[i + 1] : " "
            if c.isWhitespace {
                if let previous = result.last, identifier(previous), identifier(after) { result.append(" ") }
                continue
            }
            if "。，、！？；：".contains(c), !(before.isNumber && after.isNumber) { continue }
            if ".,!?;:".contains(c), "()[]{}<>+-=*/&|".contains(before) || "()[]{}<>+-=*/&|".contains(after) {
                result.append(c)
                continue
            }
            if "!?".contains(c), before.isASCII, before.isLetter, after.isWhitespace { continue }
            if ".,!?;:".contains(c), !(identifier(before) && identifier(after)),
               !(identifier(before) && "!?;:".contains(c)),
               !(c == "." && after.isNumber) { continue }
            result.append(c)
        }
        return result
    }
}
