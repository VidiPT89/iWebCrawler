import Foundation

@main
struct NativeChecks {
    @MainActor static func main() {
        let samples: [(String, String?)] = [
            ("example.com", "https://example.com"),
            ("  https://example.com/path?q=test#section  ", "https://example.com/path?q=test#section"),
            ("http://localhost:8080", "http://localhost:8080"),
            ("ftp://example.com/file", nil),
            ("https://user:password@example.com", nil),
            ("hello world", nil),
            ("", nil)
        ]
        for (input, expected) in samples {
            precondition(CrawlerModel.normalizedURL(input)?.absoluteString == expected, "URL validation failed: \(input)")
        }
        precondition(AppAppearance.system.scheme == nil)
        precondition(AppAppearance.light.scheme == .light)
        precondition(AppAppearance.dark.scheme == .dark)
        precondition(AppLanguage.portuguese.rawValue == "pt-PT")
        precondition(AppLanguage.english.rawValue == "en")
        let defaults = MemoryDefaults()
        defaults.values = ["language": "pt-PT", "appearance": "dark", "pageLimit": 999, "speed": -1]
        let prefs = Preferences(defaults: defaults)
        precondition(prefs.pageLimit == 20 && prefs.speed == 1)
        precondition(prefs.language == .portuguese && prefs.appearance == .dark)
        precondition(prefs.text("Olá", "Hello") == "Olá")
        prefs.language = .english; prefs.appearance = .light; prefs.speed = 2; prefs.reducedMotion = true
        let restored = Preferences(defaults: defaults)
        precondition(restored.text("Olá", "Hello") == "Hello")
        precondition(restored.appearance == .light && restored.speed == 2 && restored.reducedMotion)
        checkRobots(); checkExportAndHealth(); checkHistory(); checkDamagedHistory(); checkMapLayout()
        checkIdentifiers(); checkCitations(); checkReferenceExport(); checkExploration()
        print("Native checks passed: URL validation, locale selection, appearance mapping, preference restoration and bounds, robots.txt rules, CSV export, link health, saved history, map layout, identifiers, citations, BibTeX and RIS export, and the exploration flow.")
    }

    @MainActor static func checkRobots() {
        let robots = RobotsRules("""
        # comment
        User-agent: Googlebot
        Disallow: /

        User-agent: *
        Disallow: /private
        Allow: /private/open
        Disallow: /*.pdf$
        Disallow:
        """)
        precondition(robots.allows("/"))
        precondition(!robots.allows("/private/data"))
        precondition(robots.allows("/private/open/page"))
        precondition(!robots.allows("/files/report.pdf") && robots.allows("/files/report.pdf.html"))
        let specific = RobotsRules("User-agent: *\nDisallow: /\n\nUser-agent: iWebCrawler\nUser-agent: other\nDisallow: /admin")
        precondition(specific.allows("/wiki") && !specific.allows("/admin/x"))
        precondition(RobotsRules("").allows("/anything") && RobotsRules.allowAll.allows("/"))
        precondition(CrawlerModel.robotsPath(URL(string: "https://example.com")!) == "/")
        precondition(CrawlerModel.robotsPath(URL(string: "https://example.com/a%20b/c")!) == "/a%20b/c")
    }

    @MainActor static func checkExportAndHealth() {
        let item = Discovery(id: UUID(), title: "Say \"hi\", world", url: "https://example.com/a", type: "DOI", page: "https://example.com", status: 404)
        let csv = CollectionExport.csv([item])
        precondition(csv == "title,url,type,page,status,identifier,pages\r\n\"Say \"\"hi\"\", world\",\"https://example.com/a\",\"DOI\",\"https://example.com\",404,\"\",\"https://example.com\"\r\n", "CSV escaping failed")
        precondition(CollectionExport.csv([Discovery(id: UUID(), title: "=HYPERLINK(1)", url: "u", type: "Link", page: "p")]).contains("\"'=HYPERLINK(1)\""), "A title must not run as a formula")
        precondition(LinkHealth(status: nil) == .unchecked && LinkHealth(status: 200) == .ok && LinkHealth(status: 301) == .redirected)
        precondition(LinkHealth(status: 404) == .broken && LinkHealth(status: -1) == .unreachable && LinkHealth(status: -2) == .skipped)
        precondition(LinkHealth(status: 500).isProblem && !LinkHealth(status: -2).isProblem)
        precondition(LinkHealth(status: 403) == .restricted && LinkHealth(status: 429) == .restricted && !LinkHealth(status: 403).isProblem && LinkHealth(status: 410) == .broken)
        precondition(LinkChecker.needsGET(404) && LinkChecker.needsGET(403) && LinkChecker.needsGET(500) && LinkChecker.needsGET(-1), "A failed HEAD must be confirmed with GET")
        precondition(!LinkChecker.needsGET(200) && !LinkChecker.needsGET(301) && !LinkChecker.needsGET(429))
    }

    @MainActor static func checkHistory() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("iwebcrawler-history-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = HistoryStore(file: file)
        let first = Exploration(id: UUID(), date: Date(timeIntervalSince1970: 100), start: "https://example.com", pages: ["https://example.com"], discoveries: [])
        store.save(first)
        for i in 0..<(HistoryStore.limit + 5) { store.save(Exploration(id: UUID(), date: Date(timeIntervalSince1970: Double(200 + i)), start: "https://site\(i).org", pages: [], discoveries: [])) }
        precondition(store.items.count == HistoryStore.limit && !store.items.contains { $0.id == first.id }, "History limit failed")
        var updated = store.items[3]; updated.date = Date(timeIntervalSince1970: 10_000); store.save(updated)
        let reloaded = HistoryStore(file: file)
        precondition(reloaded.items.first?.id == updated.id && reloaded.items.count == HistoryStore.limit, "History persistence failed")
        let summary = HistorySummary(reloaded.items)
        precondition(summary.total == HistoryStore.limit && summary.latest.count == 3 && summary.latest[0].id == updated.id, "The widget summary is wrong")
        summary.write(history: file); defer { try? FileManager.default.removeItem(at: HistorySummary.file(for: file)) }
        precondition(HistorySummary.load(history: file).latest.map(\.id) == summary.latest.map(\.id))
        reloaded.delete(updated.id); precondition(HistoryStore(file: file).items.count == HistoryStore.limit - 1)
        reloaded.clear(); precondition(HistoryStore(file: file).items.isEmpty)
    }

    @MainActor static func checkMapLayout() {
        let home = "https://example.com/", next = "https://example.com/next"
        let items = [
            Discovery(id: UUID(), title: "Next", url: next + "#top", type: "Link", page: home),
            Discovery(id: UUID(), title: "Paper", url: "https://doi.org/10.1/x", type: "DOI", page: home),
            Discovery(id: UUID(), title: "Other", url: "https://other.org", type: "Link", page: next)
        ]
        let layout = MapLayout(discoveries: items, size: CGSize(width: 400, height: 400))
        precondition(layout.hubs.map(\.page) == [home, next] && layout.leaves.count == 3, "Map hubs failed")
        precondition(layout.paths.count == 1, "Explored link path missing")
        let target = layout.leaves[1].point
        precondition(layout.discovery(near: CGPoint(x: target.x + 3, y: target.y), tolerance: 10)?.title == "Paper")
        precondition(layout.discovery(near: .zero, tolerance: 10) == nil)
        precondition(MapLayout(discoveries: [], size: .zero).leaves.isEmpty)
        let quiet = MapLayout(discoveries: items, explored: [home, next, "https://example.com/login"], size: CGSize(width: 400, height: 400))
        precondition(quiet.hubs.count == 3 && quiet.paths.count == 1, "Explored pages without new links need a hub")
        let many = (0..<400).map { Discovery(id: UUID(), title: "\($0)", url: "https://e.com/\($0)", type: "Link", page: home) }
        precondition(MapLayout(discoveries: many, size: CGSize(width: 300, height: 300)).leaves.count == MapLayout.capacity)
        precondition(MapLayout.rings(for: 10) == [1] && MapLayout.rings(for: 60) == [1, 0.84] && MapLayout.rings(for: 300).count == 5 && MapLayout.rings(for: 300).last! > 0.5)
    }
}

extension NativeChecks {
    /// One entry that cannot be read must not take the others with it, nor disappear without a copy.
    @MainActor static func checkDamagedHistory() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("iwebcrawler-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("history.json"), copy = folder.appendingPathComponent("history.unreadable.json")
        // The first entry is exactly what version 1.2 wrote, without the newer properties.
        let old = """
        [{"id":"B2CA81D8-6D62-4E53-B058-443A2328E910","date":"2026-11-20T10:00:00Z","start":"https://example.com","pages":[],"discoveries":[{"id":"B2CA81D8-6D62-4E53-B058-443A2328E911","title":"A","url":"https://doi.org/10.1038/379498b0","type":"DOI","page":"https://example.com"}]}, {"id":"broken"}]
        """
        try! Data(old.utf8).write(to: file)
        let store = HistoryStore(file: file)
        precondition(store.items.count == 1 && store.items[0].discoveries[0].identifier == "10.1038/379498b0", "A damaged entry erased the history")
        precondition((try? String(contentsOf: copy, encoding: .utf8)) == #"[{"id":"broken"}]"#, "Only the unreadable entry must be kept")
        store.clear(); precondition(!FileManager.default.fileExists(atPath: copy.path), "Deleting the history must delete its copy")
    }

    static func checkIdentifiers() {
        let cases: [(String, String, String, String?)] = [
            ("DOI", "https://doi.org/10.1038/379498b0", "x", "10.1038/379498b0"),
            ("DOI", "https://doi.org/10.1002%2F%28SICI%291097-4636%28199823%2943%3A3%3C338%3A%3AAID-JBM16%3E3.0.CO%3B2-B", "10.1002/x", "10.1002/(SICI)1097-4636(199823)43:3<338::AID-JBM16>3.0.CO;2-B"),
            ("DOI", "https://www.tandfonline.com/doi/10.1080/00222930903383529/full", "x", "10.1080/00222930903383529"),
            ("DOI", "https://example.org/a", "See doi:10.1016/S0140-6736(05)67890-1).", "10.1016/S0140-6736(05)67890-1"),
            ("DOI", "https://www.biorxiv.org/content/10.1101/2020.01.01.123456v1.full.pdf", "x", "10.1101/2020.01.01.123456"),
            ("DOI", "https://www.pnas.org/doi/suppl/10.1073/pnas.1719/suppl_file/a.pdf", "x", "10.1073/pnas.1719"),
            ("PMID", "https://pubmed.ncbi.nlm.nih.gov/33270151/", "x", "33270151"),
            ("PMID", "https://www.ncbi.nlm.nih.gov/pubmed/33270151?dopt=Abstract", "x", "33270151"),
            ("PMC", "https://pmc.ncbi.nlm.nih.gov/articles/PMC7078165/", "x", "PMC7078165"),
            ("arXiv", "https://arxiv.org/abs/1706.03762v5", "x", "1706.03762"),
            ("arXiv", "https://arxiv.org/abs/hep-th/9901001", "x", "hep-th/9901001"),
            ("Bibcode", "https://ui.adsabs.harvard.edu/abs/2021SciNa.108....1Z/abstract", "x", "2021SciNa.108....1Z"),
            ("ISBN", "https://en.wikipedia.org/wiki/Special:BookSources/978-0-19-973482-5", "x", "9780199734825"),
            ("ISBN", "https://example.org/", "ISBN 0-19-973482-7", nil),
            ("ISBN", "https://example.org/", "ISBN 0-14-032872-6", "0140328726"),
            ("ISSN", "https://portal.issn.org/resource/ISSN/0161-8202", "x", "0161-8202"),
            ("S2CID", "https://api.semanticscholar.org/CorpusID:26323977", "x", "26323977"),
            ("OCLC", "https://search.worldcat.org/oclc/1059364", "x", "1059364"),
            ("hdl", "https://hdl.handle.net/10261/217081", "x", "10261/217081"),
            ("Link", "https://example.org/10.1038/379498b0", "x", nil)
        ]
        for (type, url, title, expected) in cases {
            let found = ReferenceID.extract(type: type, url: url, title: title)
            precondition(found == expected, "\(type) in \(url) | \(title): \(found ?? "nil")")
        }
    }

    static func checkCitations() {
        let csl = #"{"type":"journal-article","title":"The <i>Araneae</i> &amp; friends","container-title":["Nature"],"author":[{"family":"Selden","given":"Paul A."},{"literal":"Spider Group"}],"issued":{"date-parts":[[1996,2]]},"volume":"379","issue":"6565","page":"498-499"}"#
        let article = CitationService.parseCSL(Data(csl.utf8), doi: "10.1038/379498b0")!
        precondition(article.title == "The Araneae & friends" && article.authors.map(\.sorted) == ["Selden, Paul A.", "Spider Group"] && article.year == 1996 && article.container == "Nature" && article.kind == .article)
        precondition(article.summary == "Selden & Spider Group, 1996 · Nature")
        let pubmed = #"{"result":{"uids":["33270151","1"],"33270151":{"pubdate":"2020 Dec 3","source":"Naturwissenschaften","fulljournalname":"Die Naturwissenschaften","title":"Spiders in space.","volume":"108","issue":"1","pages":"1","authors":[{"name":"Zschokke S"},{"name":"Cushing PE"},{"name":"van der Berg A-M"}],"articleids":[{"idtype":"doi","value":"10.1007/s00114-020-01708-8"}]},"1":{"uid":"1","error":"cannot get document summary"}}}"#
        let found = CitationService.parseNCBI(Data(pubmed.utf8))
        precondition(found.count == 1 && found["33270151"]?.title == "Spiders in space" && found["33270151"]?.doi == "10.1007/s00114-020-01708-8" && found["33270151"]?.year == 2020)
        precondition(found["33270151"]!.authors.map(\.sorted) == ["Zschokke, S.", "Cushing, P. E.", "van der Berg, A.-M."], "\(found["33270151"]!.authors)")
        let book = CitationService.parseBook(Data(#"[{"title":"Biology of spiders","publisher":"Oxford University Press","date":"2011-05-01","author":[["Rainer F.","Foelix"]]}]"#.utf8), isbn: "9780199734825")!
        precondition(book.authors.map(\.natural) == ["Rainer F. Foelix"] && book.year == 2011 && book.kind == .book)
        precondition(CitationService.parseCSL(Data("<html>".utf8), doi: "x") == nil && CitationService.parseNCBI(Data()).isEmpty && CitationService.parseBook(Data("{}".utf8), isbn: "x") == nil)
    }

    @MainActor static func checkReferenceExport() {
        let citation = Citation(kind: .article, title: "100% silk_threads & {webs}", authors: [.init(name: "Müller", given: "Ana"), .init(name: "Ministry of Health, Labour and Welfare")], year: 1996, container: "Nature", volume: "379", issue: "6565", pages: "498-499", doi: "10.1038/379498B0")
        let items = [
            Discovery(id: UUID(), title: "Plain", url: "https://example.com", type: "Link", page: "p"),
            Discovery(id: UUID(), title: "Same work", url: "https://doi.org/10.1038/379498b0", type: "DOI", page: "p"),
            Discovery(id: UUID(), title: "Same work", url: "https://pubmed.ncbi.nlm.nih.gov/1234/", type: "PMID", page: "p", citation: citation),
            Discovery(id: UUID(), title: "No details", url: "https://arxiv.org/abs/1706.03762", type: "arXiv", page: "p")
        ]
        precondition(CollectionExport.works(items).map(\.type) == ["PMID", "arXiv"], "The same work must be exported once, with its details")
        let bib = CollectionExport.bibTeX(items)
        precondition(bib.hasPrefix("@article{muller1996100") || bib.hasPrefix("@article{muller1996silkthreads"), bib)
        precondition(bib.contains(#"title = {{100\% silk\_threads \& \{webs\}}}"#) && bib.contains("author = {Müller, Ana and {Ministry of Health, Labour and Welfare}}") && bib.contains("pages = {498--499}") && bib.contains("note = {PMID: 1234}"), bib)
        precondition(bib.contains("@misc{arxiv170603762,") && !bib.contains("example.com"), bib)
        let ris = CollectionExport.ris(items)
        precondition(ris.hasPrefix("TY  - JOUR\r\nTI  - 100%") && ris.contains("AU  - Müller, Ana\r\nAU  - Ministry of Health Labour and Welfare\r\n") && ris.contains("SP  - 498\r\nEP  - 499\r\n") && ris.contains("DO  - 10.1038/379498B0\r\n"), ris)
        precondition(ris.components(separatedBy: "ER  - ").count == 3, ris)
        let twins = [items[2], Discovery(id: UUID(), title: "", url: "https://doi.org/10.1/b", type: "DOI", page: "p", citation: { var c = citation; c.doi = "10.1/b"; return c }())]
        let keys = CollectionExport.bibTeX(twins).components(separatedBy: "\n").filter { $0.hasPrefix("@") }
        precondition(keys.count == 2 && Set(keys).count == 2, "Citation keys must be unique: \(keys)")
    }

    /// Drives the model with the messages the spider sends, without loading any page.
    @MainActor static func checkExploration() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("iwebcrawler-flow-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let prefs = Preferences.shared, followed = prefs.followLinks; prefs.followLinks = false
        defer { prefs.followLinks = followed }
        let home = "https://example.com/", store = HistoryStore(file: file), model = CrawlerModel(history: store)
        func link(_ path: String, _ type: String = "Link") -> [String: Any] { ["kind": "link", "url": path, "title": path, "type": type] }
        model.address = "example.com"; model.load()
        model.receive(["kind": "ready", "count": 0], from: home)
        model.receive(["kind": "late", "count": 5], from: home)
        precondition(model.linkCount == 5 && model.phase == .ready, "Links that arrive late must enable the exploration")
        model.receive(link("https://example.com/early"), from: home)
        precondition(model.discoveries.isEmpty, "Reports outside a scan must be ignored")
        model.phase = .scanning
        model.receive(link("https://example.com/a"), from: home)
        model.receive(["kind": "links", "scanned": 5, "links": [link("https://example.com/b#top"), link("https://example.com/b"), link("https://other.org/x"), link("https://example.com/q?x=1"), link("https://doi.org/10.1038/379498b0", "DOI")]], from: home)
        precondition(model.discoveries.count == 6 && model.scannedCount == 5 && model.referenceCount == 1)
        precondition(model.queue.map(\.absoluteString) == ["https://example.com/a", "https://example.com/b"], "\(model.queue)")
        model.receive(link("https://other.org/x"), from: "https://example.com/a")
        precondition(model.discoveries.count == 6 && model.discoveries[3].pages == [home, "https://example.com/a"], "A repeated link must remember every page")
        model.receive(["kind": "complete"], from: home)
        precondition(model.phase == .complete && model.finishedExplorations == 1 && store.items.count == 1)

        model.filter = "DOI"; model.prepareExport()
        precondition(model.exportFiles.count == 4)
        let csv = try! String(contentsOf: model.exportFiles[.csv]!, encoding: .utf8)
        precondition(csv.contains("10.1038/379498b0") && !csv.contains("other.org"), "The export must follow the filter")
        model.filter = "Link"; precondition(model.exportFiles.isEmpty); model.prepareExport()
        precondition(model.exportFiles.count == 2, "BibTeX and RIS need references")

        // Reopening a saved exploration must be able to go on following: this was broken in 1.2.
        let reopened = CrawlerModel(history: HistoryStore(file: file))
        reopened.restore(reopened.history.items[0])
        precondition(reopened.discoveries.count == 6 && reopened.queue.map(\.absoluteString) == ["https://example.com/a", "https://example.com/b"], "A reopened exploration lost its queue")
        // Reopening the exploration that is already open must not lose what was found since it was saved.
        reopened.phase = .scanning; reopened.receive(link("https://example.com/new"), from: home)
        reopened.restore(reopened.history.items[0])
        precondition(reopened.discoveries.count == 7, "Reopening the open exploration lost its newest link")
        let saved = reopened.history.items[0].date; reopened.pause()
        precondition(reopened.history.items[0].date == saved, "Nothing changed, so nothing should be saved again")
        // Deleting the open exploration must not bring it back when the app goes to the background.
        reopened.history.clear(); reopened.pause()
        precondition(reopened.history.items.isEmpty && HistoryStore(file: file).items.isEmpty, "Deleted history came back")
        // A website that answers from another host keeps its pages in line.
        reopened.settle(on: "other.org")
        precondition(reopened.queue.map(\.absoluteString) == ["https://other.org/x"], "\(reopened.queue)")

        reopened.open(URL(string: "iwebcrawler://explore?url=https%3A%2F%2Fexample.net%2Fpage")!)
        precondition(reopened.address == "https://example.net/page" && reopened.discoveries.isEmpty)
        reopened.open(URL(string: "iwebcrawler://explore?url=file%3A%2F%2F%2Fetc%2Fpasswd")!)
        precondition(reopened.error != nil, "Only web addresses may be opened from outside")
        for model in [model, reopened] { model.webView.stopLoading() }
    }
}

final class MemoryDefaults: UserDefaults {
    var values: [String: Any] = [:]
    override func object(forKey key: String) -> Any? { values[key] }
    override func string(forKey key: String) -> String? { values[key] as? String }
    override func double(forKey key: String) -> Double { values[key] as? Double ?? 0 }
    override func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
}
