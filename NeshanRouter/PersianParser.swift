import Foundation

struct ParsedRouteCommand {
    let rawText: String
    let normalizedText: String
    let originSavedPlace: SavedPlace?
    let destinationSavedPlace: SavedPlace?
    let destinationQuery: String
}

enum PersianParser {
    /// Normalizes Persian/Arabic characters, removes diacritics & tatweel, converts digits,
    /// normalizes ZWNJ & punctuation, and collapses consecutively repeated words/phrases.
    static func normalize(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)

        for scalar in text.unicodeScalars {
            let v = scalar.value
            // Strip Arabic/Persian diacritics & tatweel (kashida)
            if (v >= 0x064B && v <= 0x065F) || v == 0x0670 || (v >= 0x06D6 && v <= 0x06ED) || v == 0x0640 {
                continue
            }
            // Persian digits ۰-۹ -> 0-9
            if v >= 0x06F0 && v <= 0x06F9 {
                result.append(Character(UnicodeScalar(0x0030 + (v - 0x06F0))!))
                continue
            }
            // Arabic-Indic digits ٠-٩ -> 0-9
            if v >= 0x0660 && v <= 0x0669 {
                result.append(Character(UnicodeScalar(0x0030 + (v - 0x0660))!))
                continue
            }
            switch scalar {
            case "ي", "ى", "ۍ", "ې":
                result.append("ی")
            case "ك", "ګ":
                result.append("ک")
            case "ة", "ۀ", "ە":
                result.append("ه")
            case "أ", "إ", "ٱ":
                result.append("ا")
            case "ؤ":
                result.append("و")
            case "\u{200C}", "\u{200D}", "\u{00A0}", "،", ",", ".", "؟", "?", "!", ":", "؛", ";", "-", "–", "—", "(", ")", "«", "»", "\"", "'", "/":
                result.append(" ")
            default:
                result.append(Character(scalar))
            }
        }

        let tokens = result
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)

        let collapsed = collapseConsecutiveRepeats(tokens)
        return collapsed.joined(separator: " ")
    }

    /// Collapses consecutively repeated 1-word and 2-word runs (e.g. "شعبه شعبه" -> "شعبه").
    static func collapseConsecutiveRepeats(_ tokens: [String]) -> [String] {
        guard !tokens.isEmpty else { return [] }

        // Pass 1: collapse consecutive identical single tokens
        var single: [String] = []
        for tok in tokens {
            if single.last != tok {
                single.append(tok)
            }
        }

        // Pass 2: collapse consecutive identical 2-word phrases (e.g. "بانک سامان بانک سامان")
        var output: [String] = []
        var i = 0
        while i < single.count {
            if i + 3 < single.count && single[i] == single[i + 2] && single[i + 1] == single[i + 3] {
                output.append(single[i])
                output.append(single[i + 1])
                i += 4
                // Skip any further consecutive repeats of the same 2-word phrase
                while i + 1 < single.count && single[i] == output[output.count - 2] && single[i + 1] == output[output.count - 1] {
                    i += 2
                }
            } else {
                output.append(single[i])
                i += 1
            }
        }
        return output
    }

    /// Stronger normalization for fuzzy matching (also folds آ->ا and lowercases Latin).
    static func fuzzyNormalize(_ text: String) -> String {
        normalize(text)
            .replacingOccurrences(of: "آ", with: "ا")
            .replacingOccurrences(of: "ئ", with: "ی")
            .lowercased()
    }

    /// Consonant skeleton for Persian phonetic similarity:
    /// folds Persian homophones (س/ص/ث, ز/ذ/ض/ظ, ت/ط, ق/غ, ه/ح) and strips weak vowels (ا/و/ی).
    static func consonantSkeleton(_ text: String) -> String {
        let norm = fuzzyNormalize(text)
        var out = ""
        out.reserveCapacity(norm.count)
        var lastChar: Character? = nil

        for ch in norm {
            let mapped: Character?
            switch ch {
            case "ص", "ث": mapped = "س"
            case "ذ", "ض", "ظ": mapped = "ز"
            case "ط": mapped = "ت"
            case "غ": mapped = "ق"
            case "ح": mapped = "ه"
            case "ا", "و", "ی", "ع", "ء", " ":
                mapped = nil
            default:
                mapped = ch
            }
            if let m = mapped, m != lastChar {
                out.append(m)
                lastChar = m
            }
        }
        return out
    }

    /// Character trigram Dice similarity on padded strings (0.0 ... 1.0).
    static func charTrigramSimilarity(_ a: String, _ b: String) -> Double {
        let s1 = fuzzyNormalize(a).replacingOccurrences(of: " ", with: "")
        let s2 = fuzzyNormalize(b).replacingOccurrences(of: " ", with: "")
        guard !s1.isEmpty && !s2.isEmpty else { return 0.0 }
        if s1 == s2 { return 1.0 }

        func trigrams(_ s: String) -> [String: Int] {
            let padded = Array(" " + s + " ")
            guard padded.count >= 3 else { return [s: 1] }
            var counts: [String: Int] = [:]
            for i in 0...(padded.count - 3) {
                let tri = String(padded[i..<(i + 3)])
                counts[tri, default: 0] += 1
            }
            return counts
        }

        let t1 = trigrams(s1)
        let t2 = trigrams(s2)
        var intersection = 0
        var total1 = 0
        var total2 = 0
        for (k, v) in t1 {
            total1 += v
            if let v2 = t2[k] {
                intersection += min(v, v2)
            }
        }
        for (_, v) in t2 { total2 += v }
        guard total1 + total2 > 0 else { return 0.0 }
        return Double(2 * intersection) / Double(total1 + total2)
    }

    /// Normalized Levenshtein similarity (0.0 ... 1.0).
    static func levenshteinSimilarity(_ a: String, _ b: String) -> Double {
        let s1 = Array(a)
        let s2 = Array(b)
        if s1.isEmpty && s2.isEmpty { return 1.0 }
        if s1.isEmpty || s2.isEmpty { return 0.0 }
        if s1 == s2 { return 1.0 }

        let m = s1.count
        let n = s2.count
        var prev = Array(0...n)
        var curr = Array(repeating: 0, count: n + 1)

        for i in 1...m {
            curr[0] = i
            for j in 1...n {
                let cost = s1[i - 1] == s2[j - 1] ? 0 : 1
                curr[j] = min(
                    prev[j] + 1,
                    curr[j - 1] + 1,
                    prev[j - 1] + cost
                )
            }
            swap(&prev, &curr)
        }
        let dist = prev[n]
        return max(0.0, 1.0 - Double(dist) / Double(max(m, n)))
    }

    /// Token-level fuzzy overlap: for each query token, find best matching candidate token.
    static func tokenFuzzyCoverage(query: String, candidate: String) -> Double {
        let qTokens = fuzzyNormalize(query).split(separator: " ").map(String.init).filter { $0.count >= 2 }
        let cTokens = fuzzyNormalize(candidate).split(separator: " ").map(String.init)
        guard !qTokens.isEmpty && !cTokens.isEmpty else { return 0.0 }

        var sum = 0.0
        for qt in qTokens {
            let qtSkel = consonantSkeleton(qt)
            var best = 0.0
            for ct in cTokens {
                if ct == qt {
                    best = 1.0
                    break
                }
                if ct.contains(qt) || qt.contains(ct) {
                    best = max(best, 0.88)
                    continue
                }
                let lev = levenshteinSimilarity(qt, ct)
                let skel = (!qtSkel.isEmpty && !consonantSkeleton(ct).isEmpty)
                    ? levenshteinSimilarity(qtSkel, consonantSkeleton(ct))
                    : 0.0
                best = max(best, max(lev, skel * 0.92))
            }
            sum += best
        }
        return sum / Double(qTokens.count)
    }

    /// Combined Persian fuzzy score (0.0 ... 1.0) blending exact/substring, char-trigrams,
    /// Levenshtein, consonant-skeleton phonetics, and token coverage.
    static func persianFuzzyScore(query: String, candidate: String) -> Double {
        let nq = fuzzyNormalize(query)
        let nc = fuzzyNormalize(candidate)
        guard !nq.isEmpty && !nc.isEmpty else { return 0.0 }

        if nq == nc { return 1.0 }

        let tri = charTrigramSimilarity(nq, nc)
        let lev = levenshteinSimilarity(nq, nc)
        let skelQ = consonantSkeleton(nq)
        let skelC = consonantSkeleton(nc)
        let skel = (!skelQ.isEmpty && !skelC.isEmpty) ? levenshteinSimilarity(skelQ, skelC) : 0.0
        let tokCov = tokenFuzzyCoverage(query: nq, candidate: nc)

        var score = 0.30 * tri + 0.20 * lev + 0.20 * skel + 0.30 * tokCov
        if nc.contains(nq) {
            score = max(score, 0.88)
        } else if nq.contains(nc) && nc.count >= 4 {
            score = max(score, 0.72)
        }
        return min(1.0, score)
    }

    /// Strips leading Persian routing filler phrases and trailing politeness words.
    static func stripRoutingFillers(_ normalizedInput: String) -> String {
        var working = normalizedInput

        let prefixes = [
            "مسیر بده به سمت",
            "مسیر بده به",
            "مسیریابی به سمت",
            "مسیریابی به",
            "مسیریابی تا",
            "می خوام برم به سمت",
            "می خواهم برم به سمت",
            "می خوام برم به",
            "می خواهم برم به",
            "می خوام برم",
            "می خواهم برم",
            "میخوام برم به سمت",
            "میخوام برم به",
            "میخوام برم",
            "من می خوام برم",
            "من میخوام برم",
            "ببرم به سمت",
            "ببرم به",
            "ببرم",
            "برو به سمت",
            "برو به",
            "برو",
            "برم به سمت",
            "برم به",
            "برم",
            "مسیر تا",
            "مسیر به",
            "مسیر",
            "به سمت",
            "به طرف",
            "به",
            "تا"
        ]

        var changed = true
        while changed {
            changed = false
            for prefix in prefixes {
                if working == prefix {
                    working = ""
                    changed = true
                    break
                } else if working.hasPrefix(prefix + " ") {
                    working = String(working.dropFirst(prefix.count + 1))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    changed = true
                    break
                }
            }
        }

        let suffixes = ["لطفا", "ممنون", "مرسی", "تشکر"]
        for suffix in suffixes {
            if working.hasSuffix(" " + suffix) {
                working = String(working.dropLast(suffix.count + 1))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return working
    }

    static func parse(_ input: String, savedPlaces: [SavedPlace]) -> ParsedRouteCommand {
        let cleaned = normalize(input)
        var working = cleaned
        var matchedOrigin: SavedPlace? = nil

        // 1. Check if input starts with or contains "از <savedPlace>" (exact or fuzzy)
        let sortedPlaces = savedPlaces
            .flatMap { place in place.allNames.map { (place, normalize($0)) } }
            .filter { !$0.1.isEmpty }
            .sorted { $0.1.count > $1.1.count }

        for (place, alias) in sortedPlaces {
            let pattern = "از " + alias
            if let range = working.range(of: pattern) {
                matchedOrigin = place
                working.removeSubrange(range)
                working = normalize(working)
                break
            }
        }

        // 2. Strip common Persian routing lead-in phrases & politeness fillers
        working = stripRoutingFillers(working)

        // 3. Check if destination itself is a saved place (exact or very close fuzzy match)
        var matchedDest: SavedPlace? = nil
        var bestSavedScore = 0.0
        for (place, alias) in sortedPlaces {
            if working == alias {
                matchedDest = place
                bestSavedScore = 1.0
                break
            }
            let s = persianFuzzyScore(query: working, candidate: alias)
            if s >= 0.86 && s > bestSavedScore {
                bestSavedScore = s
                matchedDest = place
            }
        }

        return ParsedRouteCommand(
            rawText: input,
            normalizedText: cleaned,
            originSavedPlace: matchedOrigin,
            destinationSavedPlace: matchedDest,
            destinationQuery: working.isEmpty ? cleaned : working
        )
    }
}
