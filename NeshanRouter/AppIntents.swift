import AppIntents

struct StartVoiceRouteIntent: AppIntent {
    static var title: LocalizedStringResource = "شروع مسیریابی صوتی نشان"
    static var description = IntentDescription("اپ مسیریاب نشان را باز می‌کند و بلافاصله آماده شنیدن مقصد می‌شود.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        RouterViewModel.shared.triggerFromActionButton()
        return .result()
    }
}

struct NeshanRouterShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartVoiceRouteIntent(),
            phrases: [
                "شروع مسیریابی با \(.applicationName)",
                "مسیریابی نشان در \(.applicationName)",
                "Route with \(.applicationName)"
            ],
            shortTitle: "مسیریابی صوتی نشان",
            systemImageName: "location.north.line.fill"
        )
    }
}
