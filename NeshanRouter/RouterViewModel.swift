import Foundation
import CoreLocation

enum RouterPhase: Equatable {
    case idle
    case listening
    case transcribing
    case correcting(String)
    case searching(String)
    case choosing([SearchPlaceResult])
    case launching(String)
    case error(String)
}

@MainActor
final class RouterViewModel: ObservableObject {
    static let shared = RouterViewModel()

    @Published var phase: RouterPhase = .idle
    @Published var manualQuery: String = ""
    @Published var lastTranscript: String = ""
    @Published var correctedQuery: String = ""
    @Published var activeOrigin: SavedPlace? = nil
    @Published var shouldFocusTextField: Bool = false

    let recorder = VoiceRecorderService()
    let settings = AppSettingsStore.shared
    let location = LocationManager.shared

    private var didTriggerInitial = false

    private init() {}

    func onAppBecameActive() {
        location.requestPermissionAndRefresh()
        if !didTriggerInitial {
            didTriggerInitial = true
            if settings.autoListenOnLaunch {
                startVoiceOrFocusText()
            }
        }
    }

    func triggerFromActionButton() {
        location.requestPermissionAndRefresh()
        startVoiceOrFocusText()
    }

    func startVoiceOrFocusText() {
        if settings.hasSTTKey {
            startVoiceListening()
        } else {
            phase = .idle
            shouldFocusTextField = true
        }
    }

    func startVoiceListening() {
        guard settings.hasSTTKey else {
            phase = .error("برای شنیدن صدای فارسی، کلید API سرویس STT (مثل xAI یا OpenAI) را یک‌بار در تنظیمات وارد کنید، یا مقصد را پایین تایپ کنید.")
            shouldFocusTextField = true
            return
        }
        Task {
            do {
                phase = .listening
                try await recorder.startRecording { [weak self] url in
                    Task { @MainActor in
                        await self?.handleRecordedAudio(url: url)
                    }
                }
            } catch {
                phase = .error(error.localizedDescription)
            }
        }
    }

    func stopVoiceAndProcess() {
        if let url = recorder.stopManually() {
            Task {
                await handleRecordedAudio(url: url)
            }
        }
    }

    func cancelListening() {
        recorder.cancel()
        phase = .idle
    }

    private func handleRecordedAudio(url: URL) async {
        guard !url.path.isEmpty else {
            phase = .error("صدایی شنیده نشد. دوباره روی دکمه میکروفون بزنید.")
            return
        }
        phase = .transcribing
        do {
            let transcript = try await VoiceRecorderService.transcribe(
                fileURL: url,
                provider: settings.effectiveSTTProvider,
                endpoint: settings.effectiveEndpointForCall,
                model: settings.effectiveModelForCall,
                apiKey: settings.effectiveSTTKey
            )
            lastTranscript = transcript
            manualQuery = transcript
            await processCommand(transcript)
        } catch {
            phase = .error(error.localizedDescription)
        }
    }

    func submitManualQuery() {
        let q = manualQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        lastTranscript = q
        Task {
            await processCommand(q)
        }
    }

    func processCommand(_ text: String) async {
        correctedQuery = ""
        let parsed = PersianParser.parse(text, savedPlaces: settings.savedPlaces)
        var resolvedOrigin = parsed.originSavedPlace
        activeOrigin = resolvedOrigin

        // Direct hit on a saved destination place
        if let savedDest = parsed.destinationSavedPlace {
            launchNeshan(
                destination: savedDest.coordinate,
                destinationName: savedDest.name,
                destinationSubtitle: "مکان ذخیره‌شده",
                origin: resolvedOrigin
            )
            return
        }

        let localQuery = parsed.destinationQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !localQuery.isEmpty else {
            phase = .error("نام مقصد مشخص نشد. لطفاً دوباره بگویید یا بنویسید.")
            return
        }

        // Step 2: Optional LLM transcript correction via xAI (4s timeout, graceful fallback)
        var primaryQuery = localQuery
        var alternativeQueries: [String] = []

        let llmKey = settings.effectiveXAIKeyForLLM
        if !llmKey.isEmpty {
            phase = .correcting(localQuery)
            if let corrected = await TranscriptCorrectorService.correct(
                transcript: parsed.normalizedText,
                savedPlaces: settings.savedPlaces,
                recentDestinations: settings.recentDestinations,
                near: location.searchBiasCoordinate,
                apiKey: llmKey
            ) {
                if let dq = corrected.destination_query?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !dq.isEmpty {
                    primaryQuery = PersianParser.normalize(dq)
                    correctedQuery = primaryQuery
                }
                if let alts = corrected.alternative_queries {
                    alternativeQueries = alts
                        .map { PersianParser.normalize($0) }
                        .filter { !$0.isEmpty }
                }
                // Check if LLM detected an origin saved place we missed due to STT noise
                if resolvedOrigin == nil, let originHint = corrected.origin_hint, !originHint.isEmpty {
                    let normHint = PersianParser.fuzzyNormalize(originHint)
                    if let match = settings.savedPlaces.first(where: { place in
                        place.allNames.contains { PersianParser.persianFuzzyScore(query: normHint, candidate: $0) >= 0.78 }
                    }) {
                        resolvedOrigin = match
                        activeOrigin = match
                    }
                }
                // Check if LLM repaired destination into an exact saved place
                if let savedMatch = settings.savedPlaces.first(where: { place in
                    place.allNames.contains { PersianParser.persianFuzzyScore(query: primaryQuery, candidate: $0) >= 0.88 }
                }) {
                    launchNeshan(
                        destination: savedMatch.coordinate,
                        destinationName: savedMatch.name,
                        destinationSubtitle: "مکان ذخیره‌شده",
                        origin: resolvedOrigin
                    )
                    return
                }
            }
        }

        // Step 3: Fuzzy multi-query search across saved places, recent destinations, Neshan, and OSM
        phase = .searching(primaryQuery)
        do {
            let results = try await PlaceSearchService.searchFuzzy(
                primaryQuery: primaryQuery,
                alternativeQueries: alternativeQueries,
                originalNormalizedQuery: localQuery,
                near: location.searchBiasCoordinate,
                neshanApiKey: settings.neshanApiKey,
                savedPlaces: settings.savedPlaces,
                recentDestinations: settings.recentDestinations
            )
            if PlaceSearchService.isConfidentTopResult(results, query: primaryQuery), let top = results.first {
                launchNeshan(
                    destination: top.coordinate,
                    destinationName: top.title,
                    destinationSubtitle: top.subtitle,
                    origin: resolvedOrigin
                )
            } else {
                phase = .choosing(results)
            }
        } catch {
            phase = .error(error.localizedDescription)
        }
    }

    func selectResult(_ result: SearchPlaceResult) {
        launchNeshan(
            destination: result.coordinate,
            destinationName: result.title,
            destinationSubtitle: result.subtitle,
            origin: activeOrigin
        )
    }

    private func launchNeshan(
        destination: CLLocationCoordinate2D,
        destinationName: String,
        destinationSubtitle: String,
        origin: SavedPlace?
    ) {
        settings.recordRecentDestination(
            title: destinationName,
            subtitle: destinationSubtitle,
            coordinate: destination
        )
        phase = .launching(destinationName)
        NeshanLauncher.openRoute(
            origin: origin?.coordinate,
            destination: destination,
            vehicle: settings.defaultVehicle
        ) { [weak self] ok in
            Task { @MainActor in
                if !ok {
                    self?.phase = .error("باز کردن اپلیکیشن نشان ناموفق بود. مطمئن شوید «نشان» روی گوشی نصب است.")
                }
            }
        }
    }
}
