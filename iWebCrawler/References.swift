import Foundation

extension Discovery {
    /// The bare identifier behind a reference: `10.1038/379498b0`, `33270151`, `PMC7078165`…
    var identifier: String? { ReferenceID.extract(type: type, url: url, title: title) }
}

enum ReferenceID {
    static func extract(type: String, url: String, title: String) -> String? {
        let address = url.removingPercentEncoding ?? url
        for text in [address, title] {
            let found: String?
            switch type {
            case "DOI": found = doi(in: text, address: text == address)
            case "PMC": found = first(#"PMC\s?(\d{4,})"#, in: text).map { "PMC" + $0 }
            case "PMID": found = first(#"pubmed[^\d]*?/(\d{1,9})(?!\d)"#, in: text) ?? first(#"\bPMID:?\s*(\d{1,9})\b"#, in: text)
            case "arXiv": found = first(#"(?:arxiv\.org/[a-z]+/|arxiv:\s*)(\d{4}\.\d{4,5}|[a-z-]+(?:\.[a-z]{2})?/\d{7})"#, in: text)
            case "Bibcode": found = first(#"(?<![\dA-Za-z])((?:1[5-9]|20)\d{2}[A-Za-z0-9.&]{14}[A-Za-z.])(?![A-Za-z0-9])"#, in: text)
            case "ISBN": found = isbn(in: text)
            case "ISSN": found = first(#"(?<!\d)(\d{4}-\d{3}[\dX])(?![\dX])"#, in: text)?.uppercased()
            case "S2CID": found = first(#"(?:CorpusID:|S2CID:?\s*)(\d+)"#, in: text)
            case "OCLC": found = first(#"(?:/oclc/|/title/|OCLC:?\s*)(\d+)"#, in: text)
            case "hdl": found = first(#"(?:hdl\.handle\.net/|hdl:\s*)([\w.]+/[^\s?#]+)"#, in: text)
            default: found = nil
            }
            if let found { return found }
        }
        return nil
    }
    /// The list asks for identifiers on every redraw, so each pattern is compiled only once.
    /// NSCache and NSRegularExpression are documented as thread-safe.
    nonisolated(unsafe) private static let cache = NSCache<NSString, NSRegularExpression>()
    private static func regex(_ pattern: String) -> NSRegularExpression? {
        if let known = cache.object(forKey: pattern as NSString) { return known }
        guard let made = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        cache.setObject(made, forKey: pattern as NSString)
        return made
    }
    private static func first(_ pattern: String, in text: String) -> String? {
        guard let regex = regex(pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }
    /// The DOI in a text or address, without the punctuation and the publisher's path that may follow it.
    static func doi(in text: String, address: Bool = false) -> String? {
        // Older DOIs contain `<` and `>`, which in a title or a paragraph would rather be markup.
        guard var value = first(address ? #"(10\.\d{4,9}/[^\s"?#&]+)"# : #"(10\.\d{4,9}/[^\s"<>?#&]+)"#, in: text) else { return nil }
        while let suffix = value.range(of: #"(?:/suppl_file/.*|/(?:full|abstract|pdf|epdf|html|fulltext|meta)|\.(?:pdf|full|abstract|full-text))/?$"#, options: [.regularExpression, .caseInsensitive]) { value.removeSubrange(suffix) }
        // bioRxiv and medRxiv add the version to the address, not to the DOI.
        if value.hasPrefix("10.1101/"), let version = value.range(of: #"v\d+$"#, options: .regularExpression) { value.removeSubrange(version) }
        while let last = value.last {
            if ".,;:'/".contains(last) { value.removeLast() }
            else if last == ")", value.filter({ $0 == ")" }).count > value.filter({ $0 == "(" }).count { value.removeLast() }
            else if last == "]", value.filter({ $0 == "]" }).count > value.filter({ $0 == "[" }).count { value.removeLast() }
            else { break }
        }
        return value.split(separator: "/", maxSplits: 1).count == 2 ? value : nil
    }
    /// An ISBN-10 or ISBN-13 whose check digit is right.
    static func isbn(in text: String) -> String? {
        guard let regex = regex(#"(?<![\dX])(?:97[89][- ]?)?(?:\d[- ]?){9}[\dX](?![\dX])"#) else { return nil }
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            let value = text[range].uppercased().filter { $0.isNumber || $0 == "X" }
            let digits = value.map { $0 == "X" ? 10 : Int(String($0)) ?? 0 }
            if digits.count == 13, digits.enumerated().reduce(0, { $0 + $1.element * ($1.offset.isMultiple(of: 2) ? 1 : 3) }).isMultiple(of: 10) { return value }
            if digits.count == 10, digits.enumerated().reduce(0, { $0 + $1.element * (10 - $1.offset) }).isMultiple(of: 11) { return value }
        }
        return nil
    }
}

/// Looks up bibliographic details in public services. Only the identifier is sent, and only when the user asks.
/// doi.org answers for DOI and arXiv, the NCBI for PubMed and PMC, and Wikipedia's citation service for ISBN.
enum CitationService {
    static let supported: Set<String> = ["DOI", "arXiv", "PMID", "PMC", "ISBN"]
    enum Failure: Error { case unavailable }
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.httpAdditionalHeaders = ["User-Agent": "\(AppInfo.agent) (citations)"]
        return URLSession(configuration: config)
    }()

    /// Nil when the service does not know the reference; throws when the service cannot be reached.
    static func fetch(type: String, identifier: String) async throws -> Citation? {
        switch type {
        case "DOI": return try await csl(doi: identifier)
        case "arXiv": return try await csl(doi: "10.48550/arXiv.\(identifier)")
        case "ISBN":
            guard let url = address("https://en.wikipedia.org/api/rest_v1/data/citation/mediawiki/", identifier), let data = try await load(URLRequest(url: url)) else { return nil }
            return parseBook(data, isbn: identifier)
        default: return nil
        }
    }
    /// PubMed and PMC answer for many records at once, which keeps within the NCBI's three requests per second.
    static func fetchNCBI(type: String, identifiers: [String]) async throws -> [String: Citation] {
        let bare = identifiers.map { $0.replacingOccurrences(of: "PMC", with: "") }.joined(separator: ",")
        guard let url = URL(string: "https://eutils.ncbi.nlm.nih.gov/entrez/eutils/esummary.fcgi?db=\(type == "PMC" ? "pmc" : "pubmed")&retmode=json&id=\(bare)"),
              let data = try await load(URLRequest(url: url)) else { return [:] }
        let found = parseNCBI(data)
        return type == "PMC" ? Dictionary(uniqueKeysWithValues: found.map { ("PMC" + $0.key, $0.value) }) : found
    }
    private static func csl(doi: String) async throws -> Citation? {
        guard let url = address("https://doi.org/", doi) else { return nil }
        var request = URLRequest(url: url); request.setValue("application/vnd.citationstyles.csl+json", forHTTPHeaderField: "Accept")
        guard let data = try await load(request) else { return nil }
        return parseCSL(data, doi: doi)
    }
    private static func address(_ base: String, _ identifier: String) -> URL? {
        // A DOI may contain characters such as `<`, `#` or `?`, which must not be read as part of the address.
        identifier.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~/():;"))).flatMap { URL(string: base + $0) }
    }
    private static func load(_ request: URLRequest) async throws -> Data? {
        for attempt in 1...4 {
            let (data, response) = try await session.data(for: request)
            let http = response as? HTTPURLResponse, code = http?.statusCode ?? 0
            guard code == 429 || code >= 500 else { return (200..<300).contains(code) ? data : nil }
            // Crossref and the NCBI limit how fast they are asked: wait a little and try again.
            let asked = http?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? 0
            if attempt < 4 { try await Task.sleep(for: .seconds(min(10, max(asked, Double(attempt) * 1.5)))) }
        }
        throw Failure.unavailable
    }

    // Parsing is separate from the network, so it can be checked offline.
    static func parseCSL(_ data: Data, doi: String) -> Citation? {
        guard let item = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let title = text(item["title"]) else { return nil }
        let people = (item["author"] as? [[String: Any]] ?? item["editor"] as? [[String: Any]] ?? []).compactMap { person -> Citation.Author? in
            if let family = text(person["family"]) { return .init(name: family, given: text(person["given"])) }
            return (text(person["literal"]) ?? text(person["name"])).map { .init(name: $0) }
        }
        let dates = (item["issued"] as? [String: Any])?["date-parts"] as? [[Any]]
        let year = dates?.first?.first.flatMap { $0 as? Int ?? Int("\($0)") }
        let publisher = text(item["publisher"])
        let kind: Citation.Kind = switch text(item["type"]) ?? "" {
        case "journal-article", "article-journal", "proceedings-article", "paper-conference": .article
        case "book", "monograph", "edited-book", "reference-book": .book
        case "book-chapter", "chapter", "reference-entry": .chapter
        case "posted-content", "article": .preprint
        default: .other
        }
        return Citation(kind: kind, title: title, authors: people, year: year, container: text(item["container-title"]), volume: text(item["volume"]), issue: text(item["issue"]),
                        pages: text(item["page"]), publisher: publisher, doi: doi, isbn: text(item["ISBN"]))
    }
    static func parseNCBI(_ data: Data) -> [String: Citation] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let result = root["result"] as? [String: Any] else { return [:] }
        var found: [String: Citation] = [:]
        for uid in result["uids"] as? [String] ?? [] {
            guard let item = result[uid] as? [String: Any], item["error"] == nil, var title = text(item["title"]) else { continue }
            if title.hasSuffix("."), !title.hasSuffix("..") { title.removeLast() }
            let authors = (item["authors"] as? [[String: Any]] ?? []).compactMap { entry in text(entry["name"]).map { entry["authtype"] as? String == "CollectiveName" ? .init(name: $0) : author($0) } }
            let doi = (item["articleids"] as? [[String: Any]] ?? []).first { $0["idtype"] as? String == "doi" }.flatMap { text($0["value"]) }
            found[uid] = Citation(kind: .article, title: title, authors: authors, year: text(item["pubdate"]).flatMap { Int($0.prefix(4)) }, container: text(item["fulljournalname"]) ?? text(item["source"]),
                                  volume: text(item["volume"]), issue: text(item["issue"]), pages: text(item["pages"]), doi: doi)
        }
        return found
    }
    static func parseBook(_ data: Data, isbn: String) -> Citation? {
        guard let item = (try? JSONSerialization.jsonObject(with: data) as? [[String: Any]])?.first, let title = text(item["title"]) else { return nil }
        func people(_ key: String) -> [Citation.Author] {
            (item[key] as? [[String]] ?? []).compactMap { name in
                guard let family = name.last, !family.isEmpty else { return nil }
                return .init(name: family, given: name.count > 1 && !name[0].isEmpty ? name[0] : nil)
            }
        }
        let year = text(item["date"])?.range(of: #"\d{4}"#, options: .regularExpression).flatMap { Int((text(item["date"]) ?? "")[$0]) }
        return Citation(kind: .book, title: title, authors: people("author").isEmpty ? people("editor") : people("author"), year: year, publisher: text(item["publisher"]), isbn: isbn)
    }
    /// PubMed writes "Cushing PE": the initials go after the family name.
    private static func author(_ name: String) -> Citation.Author {
        guard let space = name.lastIndex(of: " "), name[name.index(after: space)...].allSatisfy({ $0.isUppercase || $0 == "-" }) else { return .init(name: name) }
        return .init(name: String(name[..<space]), given: name[name.index(after: space)...].map { $0 == "-" ? "-" : "\($0)." }.joined(separator: " ").replacingOccurrences(of: " - ", with: "-"))
    }
    /// A clean string from a value that may be a string, a number or a list, and may carry markup such as `<i>`.
    private static func text(_ value: Any?) -> String? {
        let raw = (value as? [Any])?.first ?? value
        guard let string = raw as? String ?? (raw as? NSNumber)?.stringValue else { return nil }
        var clean = string.replacingOccurrences(of: #"</?[a-zA-Z][^<>]*>"#, with: "", options: .regularExpression)
        for (entity, character) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] { clean = clean.replacingOccurrences(of: entity, with: character) }
        clean = clean.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        return clean.isEmpty ? nil : clean
    }
}

enum CollectionExport {
    enum Format: String, CaseIterable, Identifiable {
        case json, csv, bib, ris
        var id: String { rawValue }
        var title: String { switch self { case .json: "JSON"; case .csv: "CSV"; case .bib: "BibTeX"; case .ris: "RIS" } }
        /// BibTeX and RIS describe bibliographic references, so ordinary links stay out.
        var referencesOnly: Bool { self == .bib || self == .ris }
    }
    static func text(_ items: [Discovery], as format: Format) throws -> String {
        switch format {
        case .json:
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            return String(decoding: try encoder.encode(items), as: UTF8.self)
        case .csv: return csv(items)
        case .bib: return bibTeX(items)
        case .ris: return ris(items)
        }
    }
    static func csv(_ items: [Discovery]) -> String {
        // Titles come from any website: an apostrophe keeps a spreadsheet from running one as a formula.
        func field(_ value: String) -> String { "\"" + (value.first.map { "=+-@\t\r".contains($0) } == true ? "'" : "") + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        let rows = items.map { [field($0.title), field($0.url), field($0.type), field($0.page), $0.status.map(String.init) ?? "", field($0.identifier ?? ""), field($0.pages.joined(separator: " "))].joined(separator: ",") }
        return (["title,url,type,page,status,identifier,pages"] + rows).joined(separator: "\r\n") + "\r\n"
    }

    /// References only, and one entry per work: the same article is often linked by DOI, PubMed and PMC.
    static func works(_ items: [Discovery]) -> [Discovery] {
        var order: [String] = [], best: [String: Discovery] = [:]
        for item in items where item.isReference {
            let doi = item.citation?.doi ?? (item.type == "DOI" ? item.identifier : nil)
            let key = doi.map { "doi:" + $0.lowercased() } ?? item.identifier.map { item.type + ":" + $0 } ?? item.url
            if best[key] == nil { order.append(key); best[key] = item }
            else if best[key]?.citation == nil, item.citation != nil { best[key] = item }
        }
        return order.compactMap { best[$0] }
    }
    static func bibTeX(_ items: [Discovery]) -> String {
        var used = Set<String>()
        return works(items).map { item in
            let citation = item.citation
            let type = switch citation?.kind { case .article: "article"; case .book: "book"; case .chapter: "incollection"; default: "misc" }
            var fields: [(String, String?)] = [("title", "{" + escape(citation?.title ?? item.title) + "}")]
            if let citation {
                // Braces keep an organisation's name whole; a person's comes as "Family, Given".
                fields.append(("author", citation.authors.isEmpty ? nil : citation.authors.map { $0.given == nil && $0.name.contains(where: { " ,".contains($0) }) ? "{" + escape($0.name) + "}" : escape($0.sorted) }.joined(separator: " and ")))
                fields.append(("year", citation.year.map(String.init)))
                fields.append((citation.kind == .chapter ? "booktitle" : "journal", citation.kind == .book ? nil : citation.container.map(escape)))
                fields += [("volume", citation.volume.map(escape)), ("number", citation.issue.map(escape)), ("pages", citation.pages.map { escape($0.replacingOccurrences(of: #"\s*[-–]\s*"#, with: "--", options: .regularExpression)) }), ("publisher", citation.publisher.map(escape)), ("isbn", citation.isbn.map(escape))]
            }
            fields.append(("doi", doi(item)))
            if item.type != "DOI", let id = item.identifier, !(item.type == "ISBN" && citation?.isbn != nil) { fields.append(item.type == "ISBN" || item.type == "ISSN" ? (item.type.lowercased(), id) : ("note", escape("\(item.type): \(id)"))) }
            fields.append(("url", item.url.replacingOccurrences(of: "{", with: "%7B").replacingOccurrences(of: "}", with: "%7D")))
            let body = fields.compactMap { name, value in value.map { "  \(name) = {\($0)}" } }.joined(separator: ",\n")
            return "@\(type){\(key(item, &used)),\n\(body)\n}\n"
        }.joined(separator: "\n")
    }
    static func ris(_ items: [Discovery]) -> String {
        works(items).map { item in
            let citation = item.citation
            var lines: [(String, String?)] = [("TY", { switch citation?.kind { case .article: "JOUR"; case .book: "BOOK"; case .chapter: "CHAP"; case .preprint: "UNPB"; default: "GEN" } }())]
            lines.append(("TI", citation?.title ?? item.title))
            if let citation {
                // RIS splits names at the comma, so an organisation goes without.
                lines += citation.authors.map { ("AU", $0.given == nil ? $0.name.replacingOccurrences(of: ",", with: "") : $0.sorted) }
                lines += [("PY", citation.year.map(String.init)), ("T2", citation.container), ("VL", citation.volume), ("IS", citation.issue)]
                let range = citation.pages?.components(separatedBy: CharacterSet(charactersIn: "-–")) ?? []
                lines += [("SP", range.first), ("EP", range.count == 2 ? range[1] : nil), ("PB", citation.publisher)]
            }
            lines += [("SN", citation?.isbn ?? (["ISBN", "ISSN"].contains(item.type) ? item.identifier : nil)), ("DO", doi(item))]
            if ["PMID", "PMC", "arXiv", "Bibcode", "S2CID", "OCLC", "hdl"].contains(item.type), let id = item.identifier { lines.append(("N1", "\(item.type): \(id)")) }
            lines += [("UR", item.url), ("ER", "")]
            return lines.compactMap { tag, value in value.map { "\(tag)  - \($0.components(separatedBy: .newlines).joined(separator: " "))" } }.joined(separator: "\r\n") + "\r\n"
        }.joined(separator: "\r\n")
    }
    private static func doi(_ item: Discovery) -> String? { item.citation?.doi ?? (item.type == "DOI" ? item.identifier : nil) }
    private static func escape(_ text: String) -> String {
        text.map { character -> String in
            switch character {
            case "\\": "\\textbackslash{}"
            case "{", "}", "&", "%", "$", "#", "_": "\\\(character)"
            case "~": "\\textasciitilde{}"
            case "^": "\\textasciicircum{}"
            case "\n", "\r", "\r\n": " "
            default: String(character)
            }
        }.joined()
    }
    /// `selden1996fossil`, with a letter added when two entries would share a key.
    private static func key(_ item: Discovery, _ used: inout Set<String>) -> String {
        func plain(_ text: String) -> String {
            String((text.applyingTransform(.toLatin, reverse: false) ?? text).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en")).filter { $0.isASCII && ($0.isLetter || $0.isNumber) })
        }
        var base: String
        if let citation = item.citation {
            let word = citation.title.components(separatedBy: .whitespaces).map(plain).first { $0.count > 3 } ?? ""
            base = plain(citation.authors.first?.name ?? "") + (citation.year.map(String.init) ?? "") + word
        } else { base = plain(item.type + (item.identifier ?? "")) }
        if base.isEmpty { base = "reference" }
        var key = base, suffix = 2
        while !used.insert(key).inserted { key = "\(base)-\(suffix)"; suffix += 1 }
        return key
    }
}
