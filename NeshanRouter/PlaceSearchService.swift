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
    static func search(
        query: String,
        near bias: CLLocationCoordinate2D,
        neshanApiKey: String
    ) async throws -> [SearchPlaceResult] {
        let trimmedKey = neshanApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            if let neshanResults = try? await searchNeshan(query: query, near: bias, apiKey: trimmedKey),
               !neshanResults.isEmpty {
                return deduplicateAndSort(neshanResults, query: query)
            }
        }
        let osmResults = try await searchNominatim(query: query, near: bias)
        if osmResults.isEmpty {
            throw PlaceSearchError.noResults
        }
        return deduplicateAndSort(osmResults, query: query)
    }

    static func isConfidentTopResult(_ results: [SearchPlaceResult], query: String) -> Bool {
        guard let first = results.first else { return false }
        if results.count == 1 { return true }
        let second = results[1]

        let normQuery = PersianParser.normalize(query)
        let normFirst = PersianParser.normalize(first.title)
        let normSecond = PersianParser.normalize(second.title)

        let firstExact = normFirst == normQuery || normFirst.contains(normQuery)
        let secondExact = normSecond == normQuery

        // If first is exact and much closer than second (>25 km closer), auto-launch
        if firstExact && !secondExact {
            if let d1 = first.distanceKm, let d2 = second.distanceKm {
                if d1 < 60 && (d2 - d1) > 25 {
                    return true
                }
            }
        }
        // If both are essentially the same spot (< 0.4 km apart)
        let loc1 = CLLocation(latitude: first.latitude, longitude: first.longitude)
        let loc2 = CLLocation(latitude: second.latitude, longitude: second.longitude)
        if loc1.distance(from: loc2) < 400 && results.count == 2 {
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
        req.timeoutInterval = 12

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
        // Create a ~1.5 deg viewbox around bias (Karaj/Tehran) without bounding strictly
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
        req.setValue("NeshanRouteriOS/1.0 (personal-ios-app)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15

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

    private static func deduplicateAndSort(_ items: [SearchPlaceResult], query: String) -> [SearchPlaceResult] {
        var unique: [SearchPlaceResult] = []
        for item in items {
            let loc = CLLocation(latitude: item.latitude, longitude: item.longitude)
            let isDup = unique.contains { existing in
                let exLoc = CLLocation(latitude: existing.latitude, longitude: existing.longitude)
                return loc.distance(from: exLoc) < 150
            }
            if !isDup {
                unique.append(item)
            }
        }
        let normQ = PersianParser.normalize(query)
        return unique.sorted { a, b in
            let aExact = PersianParser.normalize(a.title) == normQ ? 0 : 1
            let bExact = PersianParser.normalize(b.title) == normQ ? 0 : 1
            if aExact != bExact { return aExact < bExact }
            return (a.distanceKm ?? 99999) < (b.distanceKm ?? 99999)
        }
    }
}
