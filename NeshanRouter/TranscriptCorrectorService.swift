import Foundation
import CoreLocation

struct CorrectedTranscript: Decodable {
    let destination_query: String?
    let alternative_queries: [String]?
    let origin_hint: String?
}

enum TranscriptCorrectorService {
    private static let endpoint = "https://api.x.ai/v1/chat/completions"
    private static let model = "grok-4.20-non-reasoning"

    private static let systemPrompt = """
    You are a Persian voice-command normalizer and geographic place-name corrector for an Iranian navigation app (Neshan / OpenStreetMap).
    The user is currently in Iran (city_hint gives their area, e.g. Karaj or Tehran).
    Speech-to-text (STT) frequently mishears Persian place names, bank branches, neighborhoods, and streets, or stutters/repeats words.
    Given the raw Persian transcript, saved_places, recent_destinations, and city_hint, return STRICT JSON ONLY:
    {
      "destination_query": "best corrected concise Persian place/address query",
      "alternative_queries": ["2 to 4 plausible alternative Persian queries"],
      "origin_hint": "exact saved place name if user said از <place>, otherwise null"
    }
    Rules:
    1. Remove filler phrases ('میخوام برم', 'ببرم', 'برو', 'مسیر بده', 'لطفا') and consecutively repeated words.
    2. Repair phonetic STT mistakes and Persian homophones (س/ص/ث, ز/ذ/ض/ظ, ت/ط, ق/غ, ح/ه) into real Iranian places, neighborhoods, streets, bank branches, hospitals, or landmarks. Know Karaj neighborhoods well (جهانشهر، گوهردشت، عظیمیه، مهرشهر، فردیس، گلشهر، باغستان، شاهین ویلا، دهقان ویلا، مهرویلا، حصارک، کمالشهر، طالقانی، هفت تیر، مصباح) and Tehran neighborhoods.
    3. For nationally famous landmarks (e.g. برج میلاد، میدان آزادی، فرودگاه امام), do NOT wrongly force Karaj unless the user said Karaj. For local places (banks, branches, streets, shops, clinics), prefer city_hint.
    4. For OpenStreetMap/Nominatim compatibility, omit generic words like 'شعبه' in the primary or at least one alternative_query (e.g. 'بانک سامان جهانشهر کرج').
    5. ALWAYS include a broader fallback query without the uncertain/garbled part (e.g. 'بانک سامان کرج') in alternative_queries so search never dead-ends.
    6. If the transcript matches or sounds like one of saved_places or recent_destinations, prefer that exact name.
    """

    static func inferCityHint(near coord: CLLocationCoordinate2D) -> String {
        let loc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        let karaj = CLLocation(latitude: 35.8327, longitude: 50.9915)
        let tehran = CLLocation(latitude: 35.6892, longitude: 51.3890)
        if loc.distance(from: karaj) < 35_000 {
            return "کرج"
        }
        if loc.distance(from: tehran) < 35_000 {
            return "تهران"
        }
        return "کرج"
    }

    /// Calls xAI fast chat completions (~0.8-1.5s, 4s timeout) to repair noisy Persian STT.
    /// Returns nil on timeout or error so caller falls back seamlessly to local normalization.
    static func correct(
        transcript: String,
        savedPlaces: [SavedPlace],
        recentDestinations: [RecentDestination],
        near bias: CLLocationCoordinate2D,
        apiKey: String
    ) async -> CorrectedTranscript? {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, let url = URL(string: endpoint) else { return nil }

        let savedNames = Array(Set(savedPlaces.flatMap { $0.allNames })).prefix(20)
        let recentNames = recentDestinations.prefix(15).map { $0.title }
        let cityHint = inferCityHint(near: bias)

        let userPayload: [String: Any] = [
            "transcript": transcript,
            "saved_places": Array(savedNames),
            "recent_destinations": recentNames,
            "city_hint": cityHint
        ]
        guard let userJSON = try? JSONSerialization.data(withJSONObject: userPayload),
              let userString = String(data: userJSON, encoding: .utf8) else {
            return nil
        }

        let body: [String: Any] = [
            "model": model,
            "temperature": 0.1,
            "max_tokens": 260,
            "response_format": ["type": "json_object"],
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userString]
            ]
        ]

        guard let bodyData = try? JSONSerialization.data(withJSONObject: body) else { return nil }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 4.0
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("NeshanRouteriOS/1.0.2", forHTTPHeaderField: "User-Agent")
        req.httpBody = bodyData

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4.0
        config.timeoutIntervalForResource = 4.5
        let session = URLSession(configuration: config)

        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            struct ChatResp: Decodable {
                struct Choice: Decodable {
                    struct Msg: Decodable { let content: String? }
                    let message: Msg
                }
                let choices: [Choice]
            }
            let chat = try JSONDecoder().decode(ChatResp.self, from: data)
            guard let rawContent = chat.choices.first?.message.content,
                  let contentData = extractJSONObject(from: rawContent).data(using: .utf8) else {
                return nil
            }
            return try JSONDecoder().decode(CorrectedTranscript.self, from: contentData)
        } catch {
            return nil
        }
    }

    private static func extractJSONObject(from text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}") {
            return String(trimmed[start...end])
        }
        return trimmed
    }
}
