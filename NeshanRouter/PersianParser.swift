import Foundation

struct ParsedRouteCommand {
    let rawText: String
    let originSavedPlace: SavedPlace?
    let destinationSavedPlace: SavedPlace?
    let destinationQuery: String
}

enum PersianParser {
    static func normalize(_ text: String) -> String {
        var s = text
            .replacingOccurrences(of: "ي", with: "ی")
            .replacingOccurrences(of: "ك", with: "ک")
            .replacingOccurrences(of: "ة", with: "ه")
            .replacingOccurrences(of: "أ", with: "ا")
            .replacingOccurrences(of: "إ", with: "ا")
            .replacingOccurrences(of: "‌", with: " ")
            .replacingOccurrences(of: "،", with: " ")
            .replacingOccurrences(of: ".", with: " ")
            .replacingOccurrences(of: "؟", with: " ")
            .replacingOccurrences(of: "!", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        while s.contains("  ") {
            s = s.replacingOccurrences(of: "  ", with: " ")
        }
        return s
    }

    static func parse(_ input: String, savedPlaces: [SavedPlace]) -> ParsedRouteCommand {
        let cleaned = normalize(input)
        var working = cleaned
        var matchedOrigin: SavedPlace? = nil

        // 1. Check if input starts with or contains "از <savedPlace>"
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

        // 2. Strip common Persian routing lead-in phrases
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

        // 3. Also strip trailing politeness fillers
        let suffixes = ["لطفا", "لطفاً", "ممنون", "مرسی"]
        for suffix in suffixes {
            if working.hasSuffix(" " + suffix) {
                working = String(working.dropLast(suffix.count + 1))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        // 4. Check if destination itself is a saved place
        var matchedDest: SavedPlace? = nil
        for (place, alias) in sortedPlaces {
            if working == alias {
                matchedDest = place
                break
            }
        }

        return ParsedRouteCommand(
            rawText: input,
            originSavedPlace: matchedOrigin,
            destinationSavedPlace: matchedDest,
            destinationQuery: working.isEmpty ? cleaned : working
        )
    }
}
