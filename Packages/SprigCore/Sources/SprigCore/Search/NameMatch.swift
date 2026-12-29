import Foundation

/// How well what's typed matches a name, for ranking Results. A higher score is a better match.
enum NameMatch {
    static let exact = 100
    static let prefix = 90
    /// The starts of the name's words in order, from the first one: "vscode" in "Visual Studio Code".
    static let wordStarts = 80
    /// The same from a later word: "code" in "Visual Studio Code".
    static let laterWordStarts = 70
    /// Anywhere else in the name: "lock" in "Clock".
    static let inside = 50

    /// The score of `typed` in `name`, or nil when it doesn't match. Case and accents don't
    /// matter. Words typed with spaces between them can match in any order.
    static func score(_ typed: String, in name: String) -> Int? {
        let typed = folded(typed).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return nil }
        let whole = folded(name)
        if whole == typed { return exact }
        if whole.hasPrefix(typed) { return prefix }
        let words = words(of: name)
        let parts = typed.split(whereSeparator: \.isWhitespace).map(String.init)
        guard parts.count > 1 else { return score(part: typed, whole: whole, words: words) }
        let scores = parts.map { score(part: $0, whole: whole, words: words) }
        guard !scores.contains(nil) else { return nil }
        return scores.compactMap(\.self).min()
    }

    private static func score(part: String, whole: String, words: [String]) -> Int? {
        for first in words.indices where startsWords(part[...], words[first...]) {
            return first == words.startIndex ? wordStarts : laterWordStarts
        }
        // One letter is inside nearly every name.
        return part.count > 1 && whole.contains(part) ? inside : nil
    }

    /// Whether `typed` is the start of the first word, then of any later ones in order, with
    /// nothing left over.
    private static func startsWords(_ typed: Substring, _ words: ArraySlice<String>) -> Bool {
        guard let word = words.first else { return false }
        var common = zip(typed, word).prefix { $0 == $1 }.count
        while common > 0 {
            let rest = typed.dropFirst(common)
            if rest.isEmpty { return true }
            for next in words.indices.dropFirst() where startsWords(rest, words[next...]) { return true }
            common -= 1
        }
        return false
    }

    /// The name's words, split at anything but letters and digits, and where a capital follows a
    /// small letter: "FaceTime" is two.
    private static func words(of name: String) -> [String] {
        var words: [String] = []
        var word = ""
        var previous: Character?
        for character in name {
            let startsWord = character.isUppercase && previous?.isLowercase == true
            if startsWord || !(character.isLetter || character.isNumber) {
                if !word.isEmpty { words.append(word) }
                word = ""
            }
            if character.isLetter || character.isNumber { word.append(character) }
            previous = character
        }
        if !word.isEmpty { words.append(word) }
        return words.map(folded)
    }

    private static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}
