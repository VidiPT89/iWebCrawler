import AppIntents
import Foundation

/// An address that arrives from Shortcuts or Siri, picked up by the window when it is ready.
@MainActor
final class IncomingAddress: ObservableObject {
    static let shared = IncomingAddress()
    @Published var address: String?
}

struct ExploreAddressIntent: AppIntent {
    static let title: LocalizedStringResource = "Explore a website"
    static let description = IntentDescription("Opens a website in iWebCrawler, ready to explore.")
    static let openAppWhenRun = true
    @Parameter(title: "Address", description: "The web address to explore.") var address: URL

    static var parameterSummary: some ParameterSummary { Summary("Explore \(\.$address)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard CrawlerModel.normalizedURL(address.absoluteString) != nil else { throw $address.needsValueError("Enter an HTTP or HTTPS address.") }
        IncomingAddress.shared.address = address.absoluteString
        return .result()
    }
}

struct WebCrawlerShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ExploreAddressIntent(), phrases: ["Explore a website with \(.applicationName)", "Explore with \(.applicationName)"], shortTitle: "Explore a website", systemImageName: "point.3.connected.trianglepath.dotted")
    }
}
