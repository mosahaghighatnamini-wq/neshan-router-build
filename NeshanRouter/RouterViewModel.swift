import Foundation
import CoreLocation

enum RouterPhase: Equatable {
    case idle
    case listening
    case transcribing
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
        let parsed = PersianParser.parse(text, savedPlaces: settings.savedPlaces)
        activeOrigin = parsed.originSavedPlace

        // Direct hit on a saved destination place
        if let savedDest = parsed.destinationSavedPlace {
            launchNeshan(
                destination: savedDest.coordinate,
                destinationName: savedDest.name,
                origin: parsed.originSavedPlace
            )
            return
        }

        let query = parsed.destinationQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            phase = .error("نام مقصد مشخص نشد. لطفاً دوباره بگویید یا بنویسید.")
            return
        }

        phase = .searching(query)
        do {
            let results = try await PlaceSearchService.search(
                query: query,
                near: location.searchBiasCoordinate,
                neshanApiKey: settings.neshanApiKey
            )
            if PlaceSearchService.isConfidentTopResult(results, query: query), let top = results.first {
                launchNeshan(
                    destination: top.coordinate,
                    destinationName: top.title,
                    origin: parsed.originSavedPlace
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
            origin: activeOrigin
        )
    }

    private func launchNeshan(
        destination: CLLocationCoordinate2D,
        destinationName: String,
        origin: SavedPlace?
    ) {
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
