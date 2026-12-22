import Foundation
import CoreLocation

enum PlaceSearchError: LocalizedError {
    case invalidURL
    case network(String)
    case noResults

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "آدرس جستجو نامعتبر است."
        case .network(let msg): return "خطای شبکه در جستجو: \(msg)"
        case .noResults: return "مکانی با این نام پیدا نشد."
        }
    }
}

enum PlaceSearchService {
    /// Builds prioritized, deduplicated search queries from primary query, LLM alternatives,
    /// OSM-friendly stripped variants (without "شعبه"), and truncated fallback queries.
    static func buildQueryVariants(
        primary: String,
        alternatives: [String],
        originalNormalized: String,
        cityHint: String
    ) -> [String] {
        var ordered: [String] = []
        var seen: Set<String> = []

        func add(_ raw: String) {
            let norm = PersianParser.normalize(raw)
            guard norm.count >= 2 else { return }
            let key = PersianParser.fuzzyNormalize(norm)
            if !seen.contains(key) {
                seen.insert(key)
                ordered.append(norm)
            }
        }

        add(primary)
        // OSM often indexes "بانک سامان" in "جهانشهر" without the word "شعبه"
        if primary.contains("شعبه") {
            add(primary.replacingOccurrences(of: "شعبه", with: " "))
        }

        for alt in alternatives {
            add(alt)
            if alt.contains("شعبه") {
                add(alt.replacingOccurrences(of: "شعبه", with: " "))
            }
        }

        // Fallback: drop trailing uncertain words from the original query
        let origTokens = PersianParser.normalize(originalNormalized)
            .split(separator: " ")
            .map(String.init)
            .filter { $0 != "شعبه" }
        if origTokens.count >= 3 {
            let head2 = origTokens.prefix(2).joined(separator: " ")
            add(head2 + " " + cityHint)
            add(head2)
        } else if origTokens.count == 2 {
            add(origTokens.joined(separator: " ") + " " + cityHint)
        }

        // Cap to 4 queries for fast response while keeping primary + alternatives + fallback
        return Array(ordered.prefix(4))
    }

    /// Backwards-compatible single-query entry point (used by SavedPlacesView) — delegates to fuzzy search.
    static func search(
        query: String,
        near bias: CLLocationCoordinate2D,
        neshanApiKey: String
    ) async throws -> [SearchPlaceResult] {
        let norm = PersianParser.normalize(query)
        return try await searchFuzzy(
            primaryQuery: norm,
            alternativeQueries: [],
            originalNormalizedQuery: norm,
            near: bias,
            neshanApiKey: neshanApiKey,
            savedPlaces: [],
            recentDestinations: []
        )
    }

    static func searchFuzzy(
        primaryQuery: String,
        alternativeQueries: [String],
        originalNormalizedQuery: String,
        near bias: CLLocationCoordinate2D,
        neshanApiKey: String,
        savedPlaces: [SavedPlace],
        recentDestinations: [RecentDestination]
    ) async throws -> [SearchPlaceResult] {
        let cityHint = TranscriptCorrectorService.inferCityHint(near: bias)
        let queries = buildQueryVariants(
            primary: primaryQuery,
            alternatives: alternativeQueries,
            originalNormalized: originalNormalizedQuery,
            cityHint: cityHint
        )

        var collected: [SearchPlaceResult] = []
        let biasLoc = CLLocation(latitude: bias.latitude, longitude: bias.longitude)

        // 1. Local fuzzy matches against Saved Places
        for place in savedPlaces {
            let bestLocalScore = ([primaryQuery, originalNormalizedQuery] + alternativeQueries)
                .flatMap { q in place.allNames.map { PersianParser.persianFuzzyScore(query: q, candidate: $0) } }
                .max() ?? 0.0
            if bestLocalScore >= 0.52 {
                let dist = biasLoc.distance(from: CLLocation(latitude: place.latitude, longitude: place.longitude)) / 1000.0
                collected.append(SearchPlaceResult(
                    title: place.name,
                    subtitle: "مکان ذخیره‌شده",
                    latitude: place.latitude,
                    longitude: place.longitude,
                    distanceKm: dist,
                    source: "ذخیره‌شده",
                    score: bestLocalScore
                ))
            }
        }

        // 2. Local fuzzy matches against Recent Destinations
        for recent in recentDestinations {
            let bestRecentScore = ([primaryQuery, originalNormalizedQuery] + alternativeQueries)
                .map { q in
                    max(
                        PersianParser.persianFuzzyScore(query: q, candidate: recent.title),
                        PersianParser.persianFuzzyScore(query: q, candidate: recent.title + " " + recent.subtitle)
                    )
                }
                .max() ?? 0.0
            if bestRecentScore >= 0.50 {
                let dist = biasLoc.distance(from: CLLocation(latitude: recent.latitude, longitude: recent.longitude)) / 1000.0
                collected.append(SearchPlaceResult(
                    title: recent.title,
                    subtitle: recent.subtitle.isEmpty ? "مقصد اخیر" : recent.subtitle,
                    latitude: recent.latitude,
                    longitude: recent.longitude,
                    distanceKm: dist,
                    source: "اخیر",
                    score: bestRecentScore
                ))
            }
        }

        // 3. Remote search: Neshan (if API key present) + Nominatim multi-query
        let trimmedNeshanKey = neshanApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        var lastNetworkError: Error? = nil

        if !trimmedNeshanKey.isEmpty {
            for q in queries.prefix(3) {
                do {
                    let res = try await searchNeshan(query: q, near: bias, apiKey: trimmedNeshanKey)
                    collected.append(contentsOf: res)
                } catch {
                    lastNetworkError = error
                }
            }
        }

        // Always also query Nominatim if Neshan isn't configured or returned few results
        if trimmedNeshanKey.isEmpty || collected.count < 3 {
            for (idx, q) in queries.enumerated() {
                if idx > 0 {
                    try? await Task.sleep(nanoseconds: 180_000_000)
                }
                do {
                    let res = try await searchNominatim(query: q, near: bias)
                    collected.append(contentsOf: res)
                } catch {
                    lastNetworkError = error
                }
            }
        }

        // 4. Last-resort fallback if still empty: strip down to first 2 words (or 1 word) + city
        if collected.isEmpty {
            let tokens = PersianParser.normalize(primaryQuery)
                .split(separator: " ")
                .map(String.init)
                .filter { $0 != "شعبه" }
            var emergencyQueries: [String] = []
            if tokens.count >= 2 {
                emergencyQueries.append(tokens.prefix(2).joined(separator: " "))
            }
            if let first = tokens.first, first.count >= 3 {
                emergencyQueries.append(first + " " + cityHint)
            }
            for eq in emergencyQueries {
                if !queries.contains(eq) {
                    if let res = try? await searchNominatim(query: eq, near: bias) {
                        collected.append(contentsOf: res)
                        if !collected.isEmpty { break }
                    }
                }
            }
        }

        if collected.isEmpty {
            if let netErr = lastNetworkError {
                throw netErr
            }
            throw PlaceSearchError.noResults
        }

        let referenceQueries = [primaryQuery] + alternativeQueries.prefix(2) + [originalNormalizedQuery]
        return rankAndDeduplicate(collected, referenceQueries: referenceQueries)
    }

    /// Computes combined score (fuzzy text + phonetic + distance + saved/recent boost), deduplicates, and sorts.
    static func rankAndDeduplicate(
        _ items: [SearchPlaceResult],
        referenceQueries: [String]
    ) -> [SearchPlaceResult] {
        let nonEmptyRefs = referenceQueries
            .map { PersianParser.normalize($0) }
            .filter { !$0.isEmpty }
        let primaryRef = nonEmptyRefs.first ?? ""

        let scored: [SearchPlaceResult] = items.map { item in
            var copy = item
            let fullText = item.subtitle.isEmpty ? item.title : "\(item.title) \(item.subtitle)"

            // Primary query gets full weight; alternative queries get 0.90 weight
            var bestTextScore = 0.0
            for (idx, q) in nonEmptyRefs.enumerated() {
                let weight = (idx == 0) ? 1.0 : 0.90
                let titleScore = PersianParser.persianFuzzyScore(query: q, candidate: item.title)
                let fullScore = PersianParser.persianFuzzyScore(query: q, candidate: fullText)
                let combinedText = max(titleScore, fullScore * 0.96) * weight
                if combinedText > bestTextScore {
                    bestTextScore = combinedText
                }
            }

            // Distance factor (0.0 ... 1.0): strongly prefers Karaj/nearby over distant cities
            let distScore: Double
            if let km = item.distanceKm {
                if km <= 5 { distScore = 1.0 }
                else if km <= 20 { distScore = 0.90 - ((km - 5) / 15.0) * 0.15 }
                else if km <= 60 { distScore = 0.75 - ((km - 20) / 40.0) * 0.30 }
                else if km <= 200 { distScore = 0.45 - ((km - 60) / 140.0) * 0.30 }
                else { distScore = 0.10 }
            } else {
                distScore = 0.4
            }

            // Source boosts for saved places & recent history
            let sourceBoost: Double
            switch item.source {
            case "ذخیره‌شده": sourceBoost = 0.20
            case "اخیر": sourceBoost = 0.14
            case "نشان": sourceBoost = 0.04
            default: sourceBoost = 0.0
            }

            // Exact title bonus against primary
            let exactBonus = (!primaryRef.isEmpty && PersianParser.fuzzyNormalize(item.title) == PersianParser.fuzzyNormalize(primaryRef)) ? 0.12 : 0.0

            copy.score = min(1.3, 0.68 * bestTextScore + 0.32 * distScore + sourceBoost + exactBonus)
            return copy
        }

        let sorted = scored.sorted { a, b in
            if abs(a.score - b.score) > 0.015 {
                return a.score > b.score
            }
            return (a.distanceKm ?? 99999) < (b.distanceKm ?? 99999)
        }

        var unique: [SearchPlaceResult] = []
        for item in sorted {
            let loc = CLLocation(latitude: item.latitude, longitude: item.longitude)
            let isDup = unique.contains { existing in
                let exLoc = CLLocation(latitude: existing.latitude, longitude: existing.longitude)
                return loc.distance(from: exLoc) < 150
            }
            if !isDup {
                unique.append(item)
            }
        }
        return Array(unique.prefix(12))
    }

    static func isConfidentTopResult(_ results: [SearchPlaceResult], query: String) -> Bool {
        guard let first = results.first else { return false }

        // Single result: auto-launch if reasonably good match
        if results.count == 1 {
            return first.score >= 0.58
        }

        let second = results[1]

        // Clearly ahead of runner-up
        if first.score >= 0.72 && (first.score - second.score) >= 0.15 {
            return true
        }

        // Exact title match and much closer than #2
        let normQuery = PersianParser.fuzzyNormalize(query)
        let normFirst = PersianParser.fuzzyNormalize(first.title)
        let normSecond = PersianParser.fuzzyNormalize(second.title)
        if (normFirst == normQuery || normFirst.contains(normQuery)) && normSecond != normQuery {
            if let d1 = first.distanceKm, let d2 = second.distanceKm, d1 < 60 && (d2 - d1) > 25 {
                return true
            }
        }

        // Both are essentially the same spot (< 400m)
        let loc1 = CLLocation(latitude: first.latitude, longitude: first.longitude)
        let loc2 = CLLocation(latitude: second.latitude, longitude: second.longitude)
        if loc1.distance(from: loc2) < 400 && results.count == 2 && first.score >= 0.60 {
            return true
        }

        return false
    }

    // MARK: - Neshan Search API v1
    private struct NeshanResponse: Decodable {
        let items: [NeshanItem]?
    }

    private struct NeshanItem: Decodable {
        let title: String?
        let address: String?
        let neighbourhood: String?
        let region: String?
        let location: NeshanLoc?
    }

    private struct NeshanLoc: Decodable {
        let x: Double
        let y: Double
    }

    private static func searchNeshan(
        query: String,
        near bias: CLLocationCoordinate2D,
        apiKey: String
    ) async throws -> [SearchPlaceResult] {
        var comps = URLComponents(string: "https://api.neshan.org/v1/search")
        comps?.queryItems = [
            URLQueryItem(name: "term", value: query),
            URLQueryItem(name: "lat", value: String(format: "%.6f", bias.latitude)),
            URLQueryItem(name: "lng", value: String(format: "%.6f", bias.longitude))
        ]
        guard let url = comps?.url else { throw PlaceSearchError.invalidURL }
        var req = URLRequest(url: url)
        req.setValue(apiKey, forHTTPHeaderField: "Api-Key")
        req.timeoutInterval = 10

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw PlaceSearchError.network("HTTP error")
        }
        let decoded = try JSONDecoder().decode(NeshanResponse.self, from: data)
        let biasLoc = CLLocation(latitude: bias.latitude, longitude: bias.longitude)

        return (decoded.items ?? []).compactMap { item in
            guard let loc = item.location, let title = item.title, !title.isEmpty else { return nil }
            let subParts = [item.neighbourhood, item.region, item.address]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let subtitle = subParts.prefix(2).joined(separator: "، ")
            let dist = biasLoc.distance(from: CLLocation(latitude: loc.y, longitude: loc.x)) / 1000.0
            return SearchPlaceResult(
                title: title,
                subtitle: subtitle,
                latitude: loc.y,
                longitude: loc.x,
                distanceKm: dist,
                source: "نشان"
            )
        }
    }

    // MARK: - OpenStreetMap Nominatim (Keyless)
    private struct NominatimItem: Decodable {
        let name: String?
        let display_name: String?
        let lat: String
        let lon: String
    }

    private static func searchNominatim(
        query: String,
        near bias: CLLocationCoordinate2D
    ) async throws -> [SearchPlaceResult] {
        let left = bias.longitude - 1.2
        let right = bias.longitude + 1.2
        let top = bias.latitude + 0.9
        let bottom = bias.latitude - 0.9

        var comps = URLComponents(string: "https://nominatim.openstreetmap.org/search")
        comps?.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "countrycodes", value: "ir"),
            URLQueryItem(name: "format", value: "jsonv2"),
            URLQueryItem(name: "limit", value: "8"),
            URLQueryItem(name: "accept-language", value: "fa"),
            URLQueryItem(name: "viewbox", value: String(format: "%.4f,%.4f,%.4f,%.4f", left, top, right, bottom))
        ]
        guard let url = comps?.url else { throw PlaceSearchError.invalidURL }

        var req = URLRequest(url: url)
        req.setValue("NeshanRouteriOS/1.0.2 (personal-ios-app)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 12

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw PlaceSearchError.network("Nominatim HTTP error")
        }
        let decoded = try JSONDecoder().decode([NominatimItem].self, from: data)
        let biasLoc = CLLocation(latitude: bias.latitude, longitude: bias.longitude)

        return decoded.compactMap { item in
            guard let lat = Double(item.lat), let lon = Double(item.lon) else { return nil }
            let display = item.display_name ?? ""
            let parts = display.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let title = (item.name?.isEmpty == false ? item.name! : (parts.first ?? query))
            let subtitle = parts.dropFirst().prefix(3).joined(separator: "، ")
            let dist = biasLoc.distance(from: CLLocation(latitude: lat, longitude: lon)) / 1000.0
            return SearchPlaceResult(
                title: title,
                subtitle: subtitle,
                latitude: lat,
                longitude: lon,
                distanceKm: dist,
                source: "OSM"
            )
        }
    }
}
