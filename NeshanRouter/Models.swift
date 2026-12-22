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

struct SearchPlaceResult: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let subtitle: String
    let latitude: Double
    let longitude: Double
    let distanceKm: Double?
    let source: String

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

    var hasNeshanKey: Bool {
        !neshanApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private init() {
        if let data = defaults.data(forKey: placesKey),
           let decoded = try? JSONDecoder().decode([SavedPlace].self, from: data) {
            savedPlaces = decoded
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
}
