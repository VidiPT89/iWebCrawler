import Foundation
#if os(iOS)
import WidgetKit
#endif

struct Exploration: Identifiable, Codable {
    let id: UUID
    var date: Date
    var start: String
    var pages: [String]
    var discoveries: [Discovery]
    /// Addresses already requested that ended somewhere else or failed, so reopening does not try them again.
    var attempted: [String]? = nil
    var host: String { URL(string: start)?.host ?? start }
    var referenceCount: Int { discoveries.filter(\.isReference).count }
}

/// What the widget shows. Widgets get very little memory, so they never read the whole history.
struct HistorySummary: Codable {
    struct Item: Codable, Identifiable {
        let id: UUID
        let date: Date
        let host: String
        let links: Int
        let references: Int
    }
    var total = 0
    var latest: [Item] = []

    init(_ items: [Exploration]) {
        total = items.count
        latest = items.prefix(3).map { Item(id: $0.id, date: $0.date, host: $0.host, links: $0.discoveries.count, references: $0.referenceCount) }
    }
    static func file(for history: URL) -> URL { history.deletingLastPathComponent().appendingPathComponent("summary.json") }
    static func load(history: URL = SharedStore.historyFile) -> HistorySummary {
        if let data = try? Data(contentsOf: file(for: history)), let summary = try? JSONDecoder().decode(HistorySummary.self, from: data) { return summary }
        // Just after an update the app may not have written a summary yet; a small history is still safe to read.
        let size = (try? history.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        return HistorySummary(size < 1_000_000 ? HistoryStore.load(from: history) : [])
    }
    func write(history: URL) {
        try? JSONEncoder().encode(self).write(to: Self.file(for: history), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

/// The App Group the iOS app shares with its widget. The Mac app has no widget and keeps everything in its own container.
enum SharedStore {
    #if os(iOS)
    static let group = "group.dev.ividi.iwebcrawler"
    #endif
    static var defaults: UserDefaults? {
        #if os(iOS)
        UserDefaults(suiteName: group)
        #else
        nil
        #endif
    }
    static var historyFile: URL {
        let own = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("iWebCrawler", isDirectory: true).appendingPathComponent("history.json")
        #if os(iOS)
        if let shared = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?.appendingPathComponent("history.json") {
            // Explorations saved before the widget existed move into the shared container once.
            if !FileManager.default.fileExists(atPath: shared.path), FileManager.default.fileExists(atPath: own.path) {
                try? FileManager.default.moveItem(at: own, to: shared)
            }
            return shared
        }
        #endif
        return own
    }
    static func reloadWidgets() {
        #if os(iOS)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }
}

/// Saved explorations, kept on this device only, newest first.
@MainActor
final class HistoryStore: ObservableObject {
    static let shared = HistoryStore()
    static let limit = 30
    @Published private(set) var items: [Exploration] = []
    private let file: URL

    init(file: URL? = nil) {
        self.file = file ?? SharedStore.historyFile
        items = Self.load(from: self.file)
        #if os(iOS)
        if !FileManager.default.fileExists(atPath: HistorySummary.file(for: self.file).path) { HistorySummary(items).write(history: self.file); SharedStore.reloadWidgets() }
        #endif
    }
    /// Reads saved explorations without touching the main actor.
    nonisolated static func load(from file: URL = SharedStore.historyFile) -> [Exploration] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let entries = try? decoder.decode([Readable].self, from: data)
        let items = (entries ?? []).compactMap(\.exploration)
        // The next save rewrites the file, so keep a copy of what this version cannot read, and only of that.
        if entries == nil || items.count < (entries ?? []).count {
            let raw = (try? JSONSerialization.jsonObject(with: data)) as? [Any] ?? []
            let lost = zip(raw, entries ?? []).filter { $1.exploration == nil }.map(\.0)
            try? ((entries == nil ? nil : try? JSONSerialization.data(withJSONObject: lost)) ?? data).write(to: unreadableCopy(of: file), options: .atomic)
        }
        return items
    }
    /// Decodes one exploration at a time, so a damaged entry never takes the rest of the history with it.
    private struct Readable: Decodable {
        let exploration: Exploration?
        init(from decoder: Decoder) throws { exploration = try? Exploration(from: decoder) }
    }
    func save(_ exploration: Exploration) {
        guard !deleted.contains(exploration.id) else { return }
        items.removeAll { $0.id == exploration.id }
        items.insert(exploration, at: 0)
        items = Array(items.sorted { $0.date > $1.date }.prefix(Self.limit))
        persist()
    }
    /// Explorations the user deleted while they were still open: they are not saved again unless exploring starts again.
    private(set) var deleted = Set<UUID>()
    func allowSaving(_ id: UUID) { deleted.remove(id) }
    func delete(_ id: UUID) { deleted.insert(id); items.removeAll { $0.id == id }; persist() }
    func clear() {
        deleted.formUnion(items.map(\.id)); items = []; persist()
        try? FileManager.default.removeItem(at: Self.unreadableCopy(of: file))
    }
    nonisolated private static func unreadableCopy(of file: URL) -> URL { file.deletingPathExtension().appendingPathExtension("unreadable.json") }

    private func persist() {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(items).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #if os(iOS)
        HistorySummary(items).write(history: file)
        SharedStore.reloadWidgets()
        #endif
    }
}
