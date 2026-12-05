//
//  FuzzyNames.swift
//  ClickyCore
//
//  Names said or typed the way they sound: "Valyonics" for Vellionix, "Velonix", "vellionics bots". Speech-to-text and quick
//  typing spell the owner's own names many ways, and an exact match then finds nothing (a coding run went looking for "Valyonics"
//  on 3 Dec and a bot's [TELL:] to a misspelt name went nowhere). Everything here is pure: a name is folded to a spelling key
//  (letters only, doubled letters and common sound-alikes merged), and two names are close when their keys are a short edit apart.
//  Exact matches always win over fuzzy ones, and a fuzzy match is only taken when one candidate is clearly the best.
//

import Foundation

public enum FuzzyNames {
    /// How close two names must be (0 to 1, from the edit distance of their spelling keys) to count as the same name.
    public static let sameNameThreshold = 0.75
    /// The best candidate must beat the runner-up by this much, or nothing is picked.
    public static let clearLeadMargin = 0.08
    /// Shorter names are too easy to mistake for each other ("Ivy" and "Ava").
    public static let shortestFuzzyName = 4

    /// Letters and digits only, lowercased, with diacritics removed.
    public static func plain(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        return String(folded.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /// A spelling key: the plain name with sound-alike spellings merged ("ph" → f, "ck"/"q"/"c" → k, "x"/"ks"/"cs" → ks, "y"/"i"/"e"
    /// in the middle → i, "z" → s, "w" → v), then doubled letters made single. "Vellionix", "Valyonics" and "Velionix" all come out
    /// within one or two edits of each other.
    public static func spellingKey(_ text: String) -> String {
        var key = plain(text)
        let swaps: [(String, String)] = [("ph", "f"), ("ck", "k"), ("qu", "kv"), ("q", "k"), ("cs", "ks"), ("x", "ks"), ("ce", "se"), ("ci", "si"),
                                         ("c", "k"), ("z", "s"), ("w", "v"), ("th", "t"), ("gh", "g"), ("ou", "u"), ("oo", "u"), ("ee", "i"),
                                         ("ea", "i"), ("ie", "i"), ("y", "i"), ("e", "i"), ("a", "i")]
        for (from, to) in swaps { key = key.replacingOccurrences(of: from, with: to) }
        var single = ""
        for character in key where single.last != character { single.append(character) }
        return single
    }

    /// Edit distance (insert, delete, change, swap two neighbours).
    public static func editDistance(_ left: String, _ right: String) -> Int {
        let a = Array(left), b = Array(right)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var table = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { table[i][0] = i }
        for j in 0...b.count { table[0][j] = j }
        for i in 1...a.count {
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                table[i][j] = min(table[i - 1][j] + 1, table[i][j - 1] + 1, table[i - 1][j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { table[i][j] = min(table[i][j], table[i - 2][j - 2] + 1) }
            }
        }
        return table[a.count][b.count]
    }

    /// How alike two names are, 0 to 1. Equal plain names are 1; otherwise the spelling keys' edit distance over the longer key.
    public static func similarity(_ left: String, _ right: String) -> Double {
        let plainLeft = plain(left), plainRight = plain(right)
        guard !plainLeft.isEmpty, !plainRight.isEmpty else { return 0 }
        if plainLeft == plainRight { return 1 }
        let keyLeft = spellingKey(left), keyRight = spellingKey(right)
        if keyLeft == keyRight { return 0.95 }
        let longest = max(keyLeft.count, keyRight.count)
        return max(0, 1 - Double(editDistance(keyLeft, keyRight)) / Double(longest))
    }

    /// Whether `said` and `name` are the same name, said or spelt differently.
    public static func sameName(_ said: String, _ name: String, threshold: Double = sameNameThreshold) -> Bool {
        let plainSaid = plain(said), plainName = plain(name)
        if plainSaid == plainName, !plainSaid.isEmpty { return true }
        guard min(plainSaid.count, plainName.count) >= shortestFuzzyName else { return false }
        return similarity(said, name) >= threshold
    }

    /// The one candidate `said` most likely means: an exact plain match first; then the closest by spelling, only when it reaches the
    /// threshold and clearly beats every other candidate. Nil when nothing is close or two are equally close.
    public static func best<Candidate>(_ said: String, among candidates: [Candidate], name: (Candidate) -> String,
                                       threshold: Double = sameNameThreshold) -> Candidate? {
        let plainSaid = plain(said)
        guard !plainSaid.isEmpty else { return nil }
        if let exact = candidates.first(where: { plain(name($0)) == plainSaid }) { return exact }
        guard plainSaid.count >= shortestFuzzyName else { return nil }
        let scored = candidates.map { (candidate: $0, score: bestWordScore(said, name($0))) }
            .filter { $0.score >= threshold }
            .sorted { $0.score > $1.score }
        guard let top = scored.first else { return nil }
        if let runnerUp = scored.dropFirst().first, top.score - runnerUp.score < clearLeadMargin { return nil }
        return top.candidate
    }

    /// A name compared with the whole of another and with each run of its words of the same length ("valyonics" against
    /// "vellionix home render" scores as against "vellionix"), so a short name said for a longer one still matches.
    public static func bestWordScore(_ said: String, _ name: String) -> Double {
        var best = similarity(said, name)
        let saidWords = words(said)
        let nameWords = words(name)
        guard !saidWords.isEmpty, nameWords.count > saidWords.count else { return best }
        for start in 0...(nameWords.count - saidWords.count) {
            let piece = nameWords[start..<(start + saidWords.count)].joined(separator: " ")
            guard plain(piece).count >= shortestFuzzyName else { continue }
            best = max(best, similarity(said, piece) - 0.02)
        }
        return best
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !$0.isEmpty }
    }

    /// Words in `text` that look like a misspelling of one of `knownNames` without being it: each as (what was written, the known name).
    /// Only words of `shortestFuzzyName` letters or more, never common English words, each known name at most once.
    public static func likelyMeant(in text: String, knownNames: [String], threshold: Double = 0.8) -> [(said: String, meant: String)] {
        let known = Array(Set(knownNames.filter { plain($0).count >= shortestFuzzyName }))
        var found: [(said: String, meant: String)] = []
        var usedNames: Set<String> = []
        let saidWords = words(text)
        for word in Set(saidWords) where word.count >= shortestFuzzyName && !commonWords.contains(word) {
            // A word that is already one of the names (or part of one) is fine as it is.
            if known.contains(where: { words($0).contains(word) || plain($0) == word }) { continue }
            let candidates = known.filter { name in words(name).contains { piece in sameName(word, piece, threshold: threshold) } }
            guard candidates.count == 1, let meant = candidates.first, usedNames.insert(meant).inserted else { continue }
            found.append((said: word, meant: meant))
        }
        return found.sorted { $0.said < $1.said }
    }

    /// Everyday words that must never be taken for a name.
    static let commonWords: Set<String> = ["about", "after", "again", "also", "because", "before", "being", "build", "check", "could", "doing",
                                           "every", "files", "first", "folder", "found", "from", "have", "here", "just", "know", "like", "mail",
                                           "make", "many", "more", "most", "much", "need", "never", "only", "other", "over", "project", "really",
                                           "should", "since", "some", "still", "that", "their", "them", "then", "there", "these", "they", "thing",
                                           "think", "this", "those", "through", "today", "very", "want", "were", "what", "when", "where", "which",
                                           "while", "will", "with", "work", "would", "your", "please", "thanks", "invoice", "invoices", "today's"]

    /// A short note for a brain's prompt naming the likely meanings, or nil when there are none.
    public static func note(for pairs: [(said: String, meant: String)]) -> String? {
        guard !pairs.isEmpty else { return nil }
        let parts = pairs.map { "\"\($0.said)\" most likely means \"\($0.meant)\"" }
        return "(Vello: names can come in misspelt or misheard. " + parts.joined(separator: "; ") + ". Use those names when you search or ask.)"
    }
}
