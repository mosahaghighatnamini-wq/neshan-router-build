import Foundation
import CoreLocation

struct SavedPlace: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var aliases: [String]
    var latitude: Double
    var longitude: Double

    var allNames: [String] {
        ([name] + aliases)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

struct RecentDestination: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var title: String
    var subtitle: String
    var latitude: Double
    var longitude: Double
    var useCount: Int = 1
    var lastUsedAt: Date = Date()

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

struct SearchPlaceResult: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let subtitle: String
    let latitude: Double
    let longitude: Double
    let distanceKm: Double?
    let source: String
    var score: Double = 0.0

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

enum VehicleType: String, CaseIterable, Codable, Identifiable {
    case car = "d"
    case motorcycle = "m"
    case transit = "p"
    case walk = "w"
    case bike = "b"

    var id: String { rawValue }

    var titleFa: String {
        switch self {
        case .car: return "خودرو"
        case .motorcycle: return "موتور"
        case .transit: return "حمل‌ونقل عمومی"
        case .walk: return "پیاده‌روی"
        case .bike: return "دوچرخه"
        }
    }

    var icon: String {
        switch self {
        case .car: return "car.fill"
        case .motorcycle: return "bicycle"
        case .transit: return "tram.fill"
        case .walk: return "figure.walk"
        case .bike: return "bicycle.circle.fill"
        }
    }
}

enum STTProvider: String, CaseIterable, Codable, Identifiable {
    case xai = "xai"
    case openaiCompatible = "openai"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .xai: return "xAI / Grok STT (پیشنهادی)"
        case .openaiCompatible: return "OpenAI / Groq Whisper"
        }
    }

    var defaultEndpoint: String {
        switch self {
        case .xai: return "https://api.grok.com/v1/stt"
        case .openaiCompatible: return "https://api.openai.com/v1/audio/transcriptions"
        }
    }

    var defaultModel: String {
        switch self {
        case .xai: return "grok-voice-transcribe-2.0"
        case .openaiCompatible: return "gpt-4o-mini-transcribe"
        }
    }
}

@MainActor
final class AppSettingsStore: ObservableObject {
    static let shared = AppSettingsStore()

    private let defaults = UserDefaults.standard
    private let placesKey = "saved_places_v1"
    private let recentsKey = "recent_destinations_v1"
    private let vehicleKey = "default_vehicle_v1"
    private let sttProviderKey = "stt_provider_v1"
    private let sttEndpointKey = "stt_endpoint_v1"
    private let sttModelKey = "stt_model_v1"
    private let autoListenKey = "auto_listen_v1"

    private let sttApiKeyKeychain = "stt_api_key"
    private let neshanApiKeyKeychain = "neshan_api_key"

    @Published var savedPlaces: [SavedPlace] = [] {
        didSet { persistPlaces() }
    }

    @Published var recentDestinations: [RecentDestination] = [] {
        didSet { persistRecents() }
    }

    @Published var defaultVehicle: VehicleType = .car {
        didSet { defaults.set(defaultVehicle.rawValue, forKey: vehicleKey) }
    }

    @Published var sttProvider: STTProvider = .xai {
        didSet { defaults.set(sttProvider.rawValue, forKey: sttProviderKey) }
    }

    @Published var sttCustomEndpoint: String = "" {
        didSet { defaults.set(sttCustomEndpoint, forKey: sttEndpointKey) }
    }

    @Published var sttCustomModel: String = "" {
        didSet { defaults.set(sttCustomModel, forKey: sttModelKey) }
    }

    @Published var autoListenOnLaunch: Bool = true {
        didSet { defaults.set(autoListenOnLaunch, forKey: autoListenKey) }
    }

    @Published var sttApiKey: String = "" {
        didSet { KeychainHelper.save(sttApiKey, forKey: sttApiKeyKeychain) }
    }

    @Published var neshanApiKey: String = "" {
        didSet { KeychainHelper.save(neshanApiKey, forKey: neshanApiKeyKeychain) }
    }

    var effectiveSTTEndpoint: String {
        let trimmed = sttCustomEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? sttProvider.defaultEndpoint : trimmed
    }

    var effectiveSTTModel: String {
        let trimmed = sttCustomModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? sttProvider.defaultModel : trimmed
    }

    var userSTTKey: Bool {
        !sttApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    var hasSTTKey: Bool { userSTTKey || !EmbeddedSecrets.xaiKey.isEmpty }
    var effectiveSTTKey: String { userSTTKey ? sttApiKey : EmbeddedSecrets.xaiKey }
    var effectiveSTTProvider: STTProvider { userSTTKey ? sttProvider : .xai }
    var effectiveEndpointForCall: String { userSTTKey ? effectiveSTTEndpoint : STTProvider.xai.defaultEndpoint }
    var effectiveModelForCall: String { userSTTKey ? effectiveSTTModel : STTProvider.xai.defaultModel }

    /// Key for xAI chat-completions transcript correction (Keychain xAI key if set, otherwise embedded xAI key).
    var effectiveXAIKeyForLLM: String {
        if userSTTKey && sttProvider == .xai {
            return sttApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return EmbeddedSecrets.xaiKey
    }

    var hasNeshanKey: Bool {
        !neshanApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private init() {
        if let data = defaults.data(forKey: placesKey),
           let decoded = try? JSONDecoder().decode([SavedPlace].self, from: data) {
            savedPlaces = decoded
        }
        if let data = defaults.data(forKey: recentsKey),
           let decoded = try? JSONDecoder().decode([RecentDestination].self, from: data) {
            recentDestinations = decoded
        }
        if let raw = defaults.string(forKey: vehicleKey),
           let v = VehicleType(rawValue: raw) {
            defaultVehicle = v
        }
        if let raw = defaults.string(forKey: sttProviderKey),
           let p = STTProvider(rawValue: raw) {
            sttProvider = p
        }
        sttCustomEndpoint = defaults.string(forKey: sttEndpointKey) ?? ""
        sttCustomModel = defaults.string(forKey: sttModelKey) ?? ""
        if defaults.object(forKey: autoListenKey) != nil {
            autoListenOnLaunch = defaults.bool(forKey: autoListenKey)
        }
        sttApiKey = KeychainHelper.read(forKey: sttApiKeyKeychain)
        neshanApiKey = KeychainHelper.read(forKey: neshanApiKeyKeychain)
    }

    private func persistPlaces() {
        if let data = try? JSONEncoder().encode(savedPlaces) {
            defaults.set(data, forKey: placesKey)
        }
    }

    private func persistRecents() {
        if let data = try? JSONEncoder().encode(recentDestinations) {
            defaults.set(data, forKey: recentsKey)
        }
    }

    func upsertPlace(_ place: SavedPlace) {
        if let idx = savedPlaces.firstIndex(where: { $0.id == place.id }) {
            savedPlaces[idx] = place
        } else {
            savedPlaces.append(place)
        }
    }

    func deletePlace(id: UUID) {
        savedPlaces.removeAll { $0.id == id }
    }

    func recordRecentDestination(title: String, subtitle: String, coordinate: CLLocationCoordinate2D) {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return }

        let targetLoc = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        if let idx = recentDestinations.firstIndex(where: { existing in
            let exLoc = CLLocation(latitude: existing.latitude, longitude: existing.longitude)
            return targetLoc.distance(from: exLoc) < 150
                || PersianParser.normalize(existing.title) == PersianParser.normalize(cleanTitle)
        }) {
            var updated = recentDestinations[idx]
            updated.useCount += 1
            updated.lastUsedAt = Date()
            if !subtitle.isEmpty { updated.subtitle = subtitle }
            recentDestinations.remove(at: idx)
            recentDestinations.insert(updated, at: 0)
        } else {
            let item = RecentDestination(
                title: cleanTitle,
                subtitle: subtitle,
                latitude: coordinate.latitude,
                longitude: coordinate.longitude,
                useCount: 1,
                lastUsedAt: Date()
            )
            recentDestinations.insert(item, at: 0)
            if recentDestinations.count > 30 {
                recentDestinations = Array(recentDestinations.prefix(30))
            }
        }
    }
}
