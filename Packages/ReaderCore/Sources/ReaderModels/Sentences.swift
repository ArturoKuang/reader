import Foundation

/// Counts sentences the same way on the Mac and the phone (`apps/mobile/src/shared/passageHelp.ts`).
public enum Sentences {
    private static let enders: Set<Character> = [".", "!", "?", "…"]
    private static let wideEnders: Set<Character> = ["。", "！", "？"]
    private static let closers: Set<Character> = ["\"", "'", "”", "’", ")", "]", "»"]
    private static let abbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "prof", "st", "jr", "sr", "vs", "etc", "e.g", "i.e", "cf", "al",
        "fig", "no", "vol", "ch", "p", "pp", "ed", "eds", "gen", "col", "sen", "rep", "hon", "rev",
    ]

    public static func count(_ text: String) -> Int {
        let characters = Array(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard characters.contains(where: { $0.isLetter || $0.isNumber }) else { return 0 }
        var total = 0
        var index = 0
        var open = false // Something has been said since the last sentence ended.
        while index < characters.count {
            let character = characters[index]
            if character.isLetter || character.isNumber { open = true }
            if wideEnders.contains(character), open {
                total += 1
                open = false
            } else if enders.contains(character), open {
                var next = index + 1
                while next < characters.count, enders.contains(characters[next]) || closers.contains(characters[next]) { next += 1 }
                if next == characters.count {
                    total += 1
                    open = false
                } else if characters[next].isWhitespace, !(character == "." && endsAbbreviation(characters, at: index)) {
                    while next < characters.count, characters[next].isWhitespace { next += 1 }
                    if next < characters.count, !characters[next].isLowercase {
                        total += 1
                        open = false
                    }
                }
                index = max(index, next - 1)
            }
            index += 1
        }
        return total + (open ? 1 : 0)
    }

    private static func endsAbbreviation(_ characters: [Character], at dot: Int) -> Bool {
        var start = dot
        while start > 0, characters[start - 1].isLetter || characters[start - 1] == "." { start -= 1 }
        let word = String(characters[start..<dot]).lowercased()
        // An initial, as in "J. Smith". "I" also ends sentences.
        if word.count == 1, word != "i" { return characters[start].isUppercase }
        return abbreviations.contains(word)
    }
}
