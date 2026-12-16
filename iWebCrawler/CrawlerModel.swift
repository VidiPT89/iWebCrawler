import SwiftUI
import WebKit

enum CrawlPhase { case loading, ready, scanning, paused, complete, waiting, failed }

@MainActor
final class CrawlerModel: NSObject, ObservableObject, WKNavigationDelegate, WKScriptMessageHandler {
    @Published var selectedDiscovery: Discovery?
    @Published var showSettings = false
    @Published var showHistory = false
    @Published var showSplash = true
    @Published var tab = 0
    @Published var search = "" { didSet { if search != oldValue { exportFiles = [:] } } }
    @Published var filter = "All" { didSet { if filter != oldValue { exportFiles = [:] } } }
    @Published var address = "https://en.wikipedia.org/wiki/Spider"
    @Published var phase: CrawlPhase = .loading
    @Published var loaded = false
    @Published var discoveries: [Discovery] = []
    @Published var pageCount = 0
    @Published var linkCount = 0
    @Published var scannedCount = 0
    @Published var error: String?
    @Published var exportFiles: [CollectionExport.Format: URL] = [:]
    @Published var isDemo = true
    @Published var checking = false
    @Published var checkedCount = 0
    @Published var checkTotal = 0
    @Published var citing = false
    @Published var citedCount = 0
    @Published var citeTotal = 0
    /// A short result to show once, such as how many references were completed.
    @Published var notice: String?
    /// Explorations of real websites finished since the app opened.
    @Published private(set) var finishedExplorations = 0
    let webView: WKWebView
    let history: HistoryStore
    private var explorationID = UUID()
    /// Something changed since the collection was last saved.
    private var unsaved = false
    private var startAddress = ""
    private var checkTask: Task<Void, Never>?
    private var robots: (host: String, rules: RobotsRules)?
    private var visited = Set<String>()
    /// Where each collected address sits in `discoveries`, which only ever grows.
    private var seen: [String: Int] = [:]
    private(set) var queue: [URL] = []
    private var queued = Set<String>()
    /// Pages opened since the address was entered or the exploration was reopened: what the page limit counts.
    private var runPages = 0
    private var collecting = false
    /// Requested addresses, which may differ from the ones in `visited` after a redirect or an error.
    private var attempted = Set<String>()
    /// A followed page had no links yet; they may still arrive.
    private var awaitingLinks = false
    /// The counters of the page on screen, which stays there when the next one cannot be opened.
    private var shown = (links: 0, scanned: 0)
    private var citeTask: Task<Void, Never>?
    private var rootHost: String?
    private var autoStart = false
    private var nextPage: Task<Void, Never>?
    private var preferences: Preferences { .shared }
    private let world = WKContentWorld.world(name: "iWebCrawler")
    private var activeNavigation: WKNavigation?
    private var darkPage = false
    var running: Bool { phase == .scanning || phase == .waiting }
    var progress: Double { linkCount > 0 ? min(1, Double(scannedCount) / Double(linkCount)) : 0 }
    /// Work that stops if the device falls asleep.
    var busy: Bool { running || checking || citing }
    var referenceCount: Int { discoveries.filter(\.isReference).count }
    var exploredPages: [String] { isDemo ? [] : visited.sorted() }
    /// Every type the spider recognises, in the order the filters show them.
    static let referenceTypes = ["DOI", "PMID", "PMC", "ISBN", "ISSN", "Bibcode", "arXiv", "S2CID", "OCLC", "hdl", "Link"]
    var problemCount: Int { discoveries.filter { $0.health.isProblem }.count }
    var availableFilters: [String] {
        ["All"] + Self.referenceTypes.filter { type in discoveries.contains { $0.type == type } } + (problemCount > 0 ? ["Broken"] : [])
    }
    private var canFollow: Bool { preferences.followLinks && !isDemo && runPages < preferences.pageLimit && !queue.isEmpty }
    /// References whose details can still be looked up.
    var citable: [Discovery] { discoveries.filter { $0.citation == nil && CitationService.supported.contains($0.type) && $0.identifier != nil } }
    var isFiltered: Bool { filter != "All" || !search.isEmpty }
    var filtered: [Discovery] {
        discoveries.filter { item in
            let matchesFilter = filter == "All" || (filter == "Broken" ? item.health.isProblem : item.type == filter)
            guard matchesFilter, !search.isEmpty else { return matchesFilter }
            let words: [String] = [item.title, item.url, item.citation?.title ?? ""] + (item.citation?.authors.map(\.natural) ?? [])
            return words.contains { $0.localizedCaseInsensitiveContains(search) }
        }
    }

    init(history: HistoryStore? = nil) {
        self.history = history ?? .shared
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        // On a Mac the window is often behind others; the spider keeps walking there.
        config.preferences.inactiveSchedulingPolicy = .none
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.navigationDelegate = self
        config.userContentController.add(self, contentWorld: world, name: "crawler")
        showDemo()
    }
    func status(_ prefs: Preferences) -> String {
        switch phase {
        case .loading: prefs.text("A abrir página…", "Opening page…")
        case .ready: linkCount == 0 ? prefs.text("Sem ligações nesta página", "No links on this page") : prefs.text("Pronto para explorar", "Ready to explore")
        case .scanning: prefs.text("A seguir o fio", "Following the thread")
        case .paused: prefs.text("Exploração em pausa", "Exploration paused")
        case .complete: prefs.text("Exploração concluída", "Exploration complete")
        case .waiting: prefs.text("A preparar a próxima página…", "Preparing the next page…")
        case .failed: prefs.text("Não foi possível continuar", "Unable to continue")
        }
    }
    func showDemo() {
        reset(); isDemo = true; rootHost = nil
        if let url = Bundle.main.url(forResource: "Demo", withExtension: "html") {
            activeNavigation = webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
    }
    private func reset() {
        pause(); activeNavigation = nil; webView.stopLoading()
        loaded = false; autoStart = false; phase = .loading; linkCount = 0; scannedCount = 0; error = nil
        clearCollection()
    }
    private func clearCollection() {
        checkTask?.cancel(); checkTask = nil; checking = false
        citeTask?.cancel(); citeTask = nil; citing = false; notice = nil; runPages = 0; collecting = false
        explorationID = UUID(); startAddress = ""; unsaved = false
        discoveries = []; seen = [:]; visited = []; attempted = []; queue = []; queued = []; pageCount = 0; exportFiles = [:]; filter = "All"; search = ""
    }
    /// Stores the current collection in the history. The offline demonstration is never saved.
    func saveExploration() {
        guard unsaved, !isDemo, !discoveries.isEmpty else { return }
        unsaved = false
        history.save(Exploration(id: explorationID, date: Date(), start: startAddress.isEmpty ? discoveries[0].page : startAddress, pages: visited.sorted(), discoveries: discoveries, attempted: attempted.subtracting(visited).sorted()))
    }
    /// Links from the widget and from other apps: `iwebcrawler://history/<id>` reopens an exploration, `iwebcrawler://history`
    /// shows the list and `iwebcrawler://explore?url=<address>` opens a page.
    func open(_ link: URL) {
        guard link.scheme == "iwebcrawler" else { return }
        if link.host == "explore" {
            guard let target = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "url" })?.value else { return }
            visit(target); return
        }
        guard link.host == "history" else { return }
        showSplash = false
        if let id = UUID(uuidString: link.lastPathComponent), let item = history.items.first(where: { $0.id == id }) { restore(item) }
        else { showHistory = true }
    }
    /// Reopens a saved exploration: its collection comes back and its first page loads, ready to continue.
    func restore(_ saved: Exploration) {
        reset(); isDemo = false
        // Leaving the current collection saves it, and it may be this very one.
        let exploration = history.items.first { $0.id == saved.id } ?? saved
        explorationID = exploration.id; startAddress = exploration.start
        discoveries = exploration.discoveries
        seen = Dictionary(exploration.discoveries.enumerated().map { ($1.url, $0) }, uniquingKeysWith: { first, _ in first })
        visited = Set(exploration.pages); attempted = Set(exploration.attempted ?? []); pageCount = visited.count
        showHistory = false; tab = 2
        guard let url = URL(string: exploration.start), ["http", "https"].contains(url.scheme ?? "") else { phase = .complete; return }
        address = url.absoluteString; rootHost = url.host
        // Pages found last time and not opened yet wait in line, so following picks up where it stopped.
        for item in discoveries { enqueue(item.url) }
        activeNavigation = webView.load(URLRequest(url: url, timeoutInterval: 30))
    }
    static func normalizedURL(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), ["https", "http"].contains(url.scheme?.lowercased() ?? ""), let host = url.host, !host.isEmpty, url.user == nil, url.password == nil, !text.contains(" ") else { return nil }
        return url
    }
    /// Opens an address that came from outside the window: a shortcut or another app.
    func visit(_ url: String) {
        showSplash = false; showSettings = false; showHistory = false
        explore(url)
    }
    func explore(_ url: String) {
        selectedDiscovery = nil; address = url; load(); tab = 0
    }
    func load() {
        guard let url = Self.normalizedURL(address) else { error = preferences.text("Introduz um endereço HTTP ou HTTPS válido.", "Enter a valid HTTP or HTTPS address."); return }
        reset(); isDemo = false; rootHost = url.host; address = url.absoluteString; startAddress = address
        activeNavigation = webView.load(URLRequest(url: url, timeoutInterval: 30))
    }
    func toggle() {
        if running { pause(); return }
        guard loaded, linkCount > 0 else { return }
        // Resuming goes on the way it was going.
        if phase == .paused, collecting { collectAll(); return }
        collecting = false; history.allowSaving(explorationID); unsaved = true
        if scannedCount >= linkCount && canFollow { scheduleNext(); return }
        phase = .scanning; configure(dark: darkPage)
        evaluate("window.__crawler?.start()")
    }
    /// Collects every link at once, without the walk. Pages followed afterwards are collected the same way.
    func collectAll() {
        guard loaded, linkCount > 0, phase != .waiting else { return }
        collecting = true; history.allowSaving(explorationID); unsaved = true
        if phase != .scanning, scannedCount >= linkCount && canFollow { scheduleNext(); return }
        phase = .scanning; configure(dark: darkPage)
        evaluate("window.__crawler?.collect()")
    }
    func pause() {
        nextPage?.cancel(); nextPage = nil; autoStart = false; awaitingLinks = false
        if running { phase = .paused }
        evaluate("window.__crawler?.pause()")
        saveExploration()
    }
    func configure(dark: Bool) {
        darkPage = dark
        let options: [String: Any] = ["speed": preferences.speed, "reducedMotion": preferences.reducedMotion, "language": preferences.language.rawValue, "dark": dark]
        guard let data = try? JSONSerialization.data(withJSONObject: options), let json = String(data: data, encoding: .utf8) else { return }
        evaluate("window.__crawler?.configure(\(json))")
    }
    private func evaluate(_ script: String) { webView.evaluateJavaScript(script, in: nil, in: world) { _ in } }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard navigation === activeNavigation else { return }
        if let url = webView.url { visited.insert(canonical(url).absoluteString); runPages += 1 }
        pageCount = visited.count
        if !isDemo, let url = webView.url { address = url.absoluteString; settle(on: url.host) }
        guard let path = Bundle.main.url(forResource: "Spider", withExtension: "js"), let script = try? String(contentsOf: path, encoding: .utf8) else {
            error = preferences.text("Não foi possível carregar a animação.", "The animation could not be loaded."); phase = .failed; return
        }
        webView.evaluateJavaScript(script, in: nil, in: world) { [weak self] result in
            if case .failure(let error) = result { self?.fail(error) }
        }
    }
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if loaded { shown = (linkCount, scannedCount) }
        activeNavigation = navigation; loaded = false; scannedCount = 0; linkCount = 0; phase = .loading
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { if navigation === activeNavigation { fail(error) } }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { if navigation === activeNavigation { fail(error) } }
    private func fail(_ error: Error) {
        // WebKit also reports here, as error 102, every page the policies below turned away; those already explained why.
        let code = error as NSError
        guard code.code != NSURLErrorCancelled, !(code.domain == "WebKitErrorDomain" && code.code == 102) else { return }
        if autoStart { skipPage(); return }
        pause(); loaded = false; phase = .failed
        self.error = preferences.text("Não foi possível abrir a página. Verifica o endereço e a ligação à internet.", "Could not open this page. Check the address and your internet connection.")
    }
    /// A followed page could not be opened: the previous one is still on screen, and the exploration goes on to the next.
    private func skipPage() {
        autoStart = false; runPages += 1
        loaded = true; (linkCount, scannedCount) = shown
        finishPage()
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        pause(); loaded = false; phase = .failed
        error = preferences.text("A página foi interrompida. Abre-a novamente para continuar.", "The page was interrupted. Open it again to continue.")
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.targetFrame?.isMainFrame != false else { return .allow }
        guard let url = action.request.url, ["http", "https", "file"].contains(url.scheme ?? "") else { return .cancel }
        // At launch, a page asked for by the widget or a shortcut can arrive while the demonstration is still opening.
        // WebKit may then take the demonstration as the newest request and drop the website, so it is asked for again.
        if url.isFileURL, !isDemo {
            if let wanted = URL(string: address) {
                Task { if !isDemo, phase == .loading { activeNavigation = webView.load(URLRequest(url: wanted, timeoutInterval: 30)) } }
            }
            return .cancel
        }
        if autoStart, url.host != rootHost { skipPage(); return .cancel }
        if action.navigationType == .linkActivated {
            pause()
            if isDemo { clearCollection(); isDemo = false; startAddress = url.absoluteString }
            runPages = 0; settle(on: url.host)
            if action.targetFrame == nil { activeNavigation = webView.load(action.request); return .cancel }
        }
        return .allow
    }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard response.isForMainFrame else { return .allow }
        if let http = response.response as? HTTPURLResponse, http.statusCode >= 400 {
            if autoStart { skipPage(); return .cancel }
            pause(); phase = .failed; loaded = false
            error = preferences.text("O site devolveu um erro", "The website returned an error") + " (HTTP \(http.statusCode))."
            return .cancel
        }
        guard response.response.mimeType == "text/html" || response.response.mimeType == "application/xhtml+xml" else {
            if autoStart { skipPage(); return .cancel }
            pause(); loaded = false; phase = .failed
            error = preferences.text("Este explorador trabalha com páginas HTML. Abre um endereço de página, em vez de um ficheiro.", "This explorer works with HTML pages. Open a page address rather than a file.")
            return .cancel
        }
        return .allow
    }
    private func canonical(_ url: URL) -> URL {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false); parts?.fragment = nil
        return parts?.url ?? url
    }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let data = message.body as? [String: Any] else { return }
        receive(data, from: isDemo ? "iWebCrawler Demo" : webView.url.map { canonical($0).absoluteString } ?? "")
    }
    /// Handles one report from the spider.
    func receive(_ data: [String: Any], from page: String) {
        guard let kind = data["kind"] as? String else { return }
        if kind == "late" {
            // Links that the page added after loading.
            guard phase == .ready || awaitingLinks, linkCount == 0 else { return }
            linkCount = data["count"] as? Int ?? 0
            if awaitingLinks { awaitingLinks = false; nextPage?.cancel(); phase = .ready; explorePage() }
            return
        }
        // A page that is being replaced can still report a few links; they must not join the new collection.
        if kind != "ready" && phase != .scanning { return }
        switch kind {
        case "ready":
            loaded = true; linkCount = data["count"] as? Int ?? 0; phase = .ready
            configure(dark: darkPage)
            if autoStart { autoStart = false; if linkCount == 0 { waitForLinks() } else { explorePage() } }
        case "count": linkCount = data["count"] as? Int ?? linkCount
        case "progress": scannedCount = data["scanned"] as? Int ?? scannedCount
        case "link": add([data], from: page)
        case "links":
            add(data["links"] as? [[String: Any]] ?? [], from: page)
            scannedCount = data["scanned"] as? Int ?? scannedCount
        case "complete": finishPage()
        default: break
        }
    }
    private func explorePage() { if collecting { collectAll() } else { toggle() } }
    /// The spider looks for late links during five seconds; after that, the page really has none.
    private func waitForLinks() {
        awaitingLinks = true; phase = .waiting; nextPage?.cancel()
        nextPage = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5.5))
            guard !Task.isCancelled, let self else { return }
            self.awaitingLinks = false; self.finishPage()
        }
    }
    private func add(_ links: [[String: Any]], from page: String) {
        var updated = discoveries
        for link in links {
            guard let url = link["url"] as? String, let title = link["title"] as? String else { continue }
            enqueue(url)
            if let index = seen[url] {
                if !updated[index].pages.contains(page) { updated[index].alsoOn = (updated[index].alsoOn ?? []) + [page] }
            } else {
                seen[url] = updated.count
                updated.append(Discovery(id: UUID(), title: title, url: url, type: link["type"] as? String ?? "Link", page: page))
            }
        }
        discoveries = updated; exportFiles = [:]; unsaved = true
    }
    /// Follows the website the page really belongs to: `example.com` often redirects to `www.example.com`.
    func settle(on host: String?) {
        guard host != rootHost else { return }
        rootHost = host; queue = []; queued = []
        for item in discoveries { enqueue(item.url) }
    }
    /// Puts a page of the same website in line to be followed, unless it was already opened.
    private func enqueue(_ address: String) {
        guard let rootHost, let next = URL(string: address), next.host == rootHost, next.query == nil, ["http", "https"].contains(next.scheme ?? "") else { return }
        let candidate = canonical(next)
        if !visited.contains(candidate.absoluteString), !attempted.contains(candidate.absoluteString), queued.insert(candidate.absoluteString).inserted { queue.append(candidate) }
    }
    private func finishPage() {
        phase = .complete
        saveExploration()
        if canFollow { scheduleNext() } else if !isDemo { finishedExplorations += 1 }
    }
    private func scheduleNext() {
        nextPage?.cancel(); phase = .waiting
        nextPage = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            guard self.preferences.followLinks, self.runPages < self.preferences.pageLimit else { self.phase = .complete; return }
            let rules = await self.robotsRules()
            guard !Task.isCancelled else { return }
            guard let rules else {
                self.phase = .complete
                self.notice = self.preferences.text("Não foi possível ler o robots.txt deste site, por isso a aranha não seguiu mais páginas. Carrega em Explorar para tentar de novo.", "This website’s robots.txt could not be read, so the spider followed no more pages. Choose Explore to try again.")
                return
            }
            while let first = self.queue.first, self.visited.contains(first.absoluteString) || !rules.allows(Self.robotsPath(first)) { self.queue.removeFirst() }
            guard !self.queue.isEmpty else { self.phase = .complete; return }
            let next = self.queue.removeFirst(); self.autoStart = true; self.attempted.insert(next.absoluteString)
            self.activeNavigation = self.webView.load(URLRequest(url: next, timeoutInterval: 30))
        }
    }
    private func robotsRules() async -> RobotsRules? {
        guard let host = rootHost else { return .allowAll }
        if let robots, robots.host == host { return robots.rules }
        guard let rules = await RobotsRules.fetch(host: host) else { return nil }
        robots = (host, rules)
        return rules
    }
    nonisolated static func robotsPath(_ url: URL) -> String {
        let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? url.path
        return path.isEmpty ? "/" : path
    }
    /// Links never checked, and those whose server did not answer last time.
    var checkable: [Discovery] { discoveries.filter { $0.status == nil || $0.status == -1 } }
    /// Checks every unchecked link, four at a time. Calling it again while it runs stops the check.
    func checkLinks() {
        if checking { checkTask?.cancel(); checkTask = nil; checking = false; saveExploration(); return }
        let pending = checkable.map { ($0.id, $0.url) }
        guard !pending.isEmpty else { return }
        checking = true; checkedCount = 0; checkTotal = pending.count
        checkTask = Task { [weak self] in
            await withTaskGroup(of: (UUID, Int?).self) { group in
                var remaining = pending[...]
                func enqueue() {
                    guard let (id, url) = remaining.popFirst() else { return }
                    group.addTask { (id, await LinkChecker.status(of: url)) }
                }
                for _ in 0..<4 { enqueue() }
                for await (id, status) in group {
                    guard let self, !Task.isCancelled else { group.cancelAll(); return }
                    guard let status else {
                        group.cancelAll()
                        self.error = self.preferences.text("Sem ligação à internet. A verificação parou e podes continuá-la mais tarde.", "No internet connection. Checking stopped and you can continue it later.")
                        break
                    }
                    if let index = self.discoveries.firstIndex(where: { $0.id == id }) { self.discoveries[index].status = status }
                    self.checkedCount += 1; self.exportFiles = [:]; self.unsaved = true
                    enqueue()
                }
            }
            guard let self, !Task.isCancelled else { return }
            self.checking = false; self.saveExploration()
        }
    }
    /// Looks up title, authors and year for the references that have none yet. Calling it again while it runs stops it.
    func fetchCitations() {
        if citing { citeTask?.cancel(); citeTask = nil; citing = false; saveExploration(); return }
        let pending = citable.compactMap { item in item.identifier.map { (id: item.id, type: item.type, identifier: $0) } }
        guard !pending.isEmpty else { return }
        citing = true; citedCount = 0; citeTotal = pending.count; notice = nil
        citeTask = Task { [weak self] in
            var found = 0, unreachable = false
            for type in ["PMID", "PMC"] {
                let group = pending.filter { $0.type == type }
                for start in stride(from: 0, to: group.count, by: 100) {
                    let batch = group[start..<min(start + 100, group.count)]
                    var answers: [String: Citation] = [:]
                    do { answers = try await CitationService.fetchNCBI(type: type, identifiers: batch.map(\.identifier)) } catch { unreachable = true }
                    guard let self, !Task.isCancelled else { return }
                    for item in batch { if let citation = answers[item.identifier] { self.cite(item.id, citation); found += 1 } }
                    self.citedCount += batch.count
                }
            }
            await withTaskGroup(of: (UUID, Result<Citation?, any Error>).self) { group in
                var remaining = pending.filter { $0.type != "PMID" && $0.type != "PMC" }[...]
                func enqueue() {
                    guard let item = remaining.popFirst() else { return }
                    group.addTask {
                        do { return (item.id, .success(try await CitationService.fetch(type: item.type, identifier: item.identifier))) } catch { return (item.id, .failure(error)) }
                    }
                }
                for _ in 0..<2 { enqueue() }
                for await (id, answer) in group {
                    guard let self, !Task.isCancelled else { group.cancelAll(); return }
                    switch answer {
                    case .success(let citation?): self.cite(id, citation); found += 1
                    case .success(nil): break
                    case .failure: unreachable = true
                    }
                    self.citedCount += 1
                    enqueue()
                }
            }
            guard let self, !Task.isCancelled else { return }
            self.citing = false; self.saveExploration()
            let total = pending.count
            self.notice = self.preferences.text("Dados obtidos para \(found) de \(total) referências.", "Details found for \(found) of \(total) references.")
                + (unreachable ? self.preferences.text(" Alguns serviços não responderam. Tenta de novo mais tarde.", " Some services did not answer. Try again later.") : "")
        }
    }
    private func cite(_ id: UUID, _ citation: Citation) {
        guard let index = discoveries.firstIndex(where: { $0.id == id }) else { return }
        discoveries[index].citation = citation; exportFiles = [:]; unsaved = true
    }
    /// Writes what the list shows, so a filter or a search also narrows the export.
    func prepareExport() {
        do {
            let items = filtered, stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let folder = FileManager.default.temporaryDirectory
            // Earlier exports were already shared or given up on.
            for old in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where old.lastPathComponent.hasPrefix("iWebCrawler-2") { try? FileManager.default.removeItem(at: old) }
            var files: [CollectionExport.Format: URL] = [:]
            for format in CollectionExport.Format.allCases where !format.referencesOnly || items.contains(where: \.isReference) {
                let file = folder.appendingPathComponent("iWebCrawler-\(stamp).\(format.rawValue)")
                try Data(CollectionExport.text(items, as: format).utf8).write(to: file, options: .atomic)
                files[format] = file
            }
            exportFiles = files
        } catch { self.error = preferences.text("Não foi possível preparar os ficheiros.", "Could not prepare the files.") }
    }
}
