import Foundation

/// One link found by the spider. Shared with the widget, so it stays free of WebKit and SwiftUI.
/// New properties are optional, so explorations saved by older versions keep opening.
struct Discovery: Identifiable, Codable {
    let id: UUID
    let title: String
    let url: String
    let type: String
    let page: String
    var status: Int? = nil
    /// Other explored pages that have the same link, in the order they were found.
    var alsoOn: [String]? = nil
    var citation: Citation? = nil
    var host: String { URL(string: url)?.host ?? url }
    var health: LinkHealth { LinkHealth(status: status) }
    var isReference: Bool { type != "Link" }
    var pages: [String] { [page] + (alsoOn ?? []) }
}

/// Bibliographic details of a reference, fetched only when the user asks for them.
struct Citation: Codable, Equatable {
    enum Kind: String, Codable { case article, book, chapter, preprint, other }
    /// A person has a family and a given name; an organisation has only a name, which may contain commas.
    struct Author: Codable, Equatable {
        var name: String
        var given: String? = nil
        var natural: String { [given, name].compactMap { $0 }.joined(separator: " ") }
        var sorted: String { [name, given].compactMap { $0 }.joined(separator: ", ") }
    }
    var kind: Kind
    var title: String
    var authors: [Author] = []
    var year: Int? = nil
    var container: String? = nil
    var volume: String? = nil
    var issue: String? = nil
    var pages: String? = nil
    var publisher: String? = nil
    var doi: String? = nil
    var isbn: String? = nil

    /// "Selden, 1996 · Nature"
    var summary: String {
        let families = authors.map(\.name)
        let who = families.isEmpty ? nil : families.count > 2 ? families[0] + " et al." : families.joined(separator: " & ")
        return [[who, year.map(String.init)].compactMap { $0 }.joined(separator: ", "), container ?? publisher ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// How the app introduces itself to the servers it asks directly.
enum AppInfo {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.3"
    static let agent = "iWebCrawler/\(version)"
}
