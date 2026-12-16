import Foundation

enum LinkHealth: Equatable {
    case unchecked, ok, redirected, restricted, broken, unreachable, skipped
    /// Answers that usually mean the website refuses automated checks, not that the page is gone.
    static let restrictedCodes: Set<Int> = [401, 403, 405, 429, 999]
    init(status: Int?) {
        switch status {
        case nil: self = .unchecked
        case -2: self = .skipped
        case -1: self = .unreachable
        case let code? where code < 300: self = .ok
        case let code? where code < 400: self = .redirected
        case let code? where Self.restrictedCodes.contains(code): self = .restricted
        default: self = .broken
        }
    }
    var isProblem: Bool { self == .broken || self == .unreachable }
}

/// Checks a link without following redirects, so a 3xx answer is reported as a redirect.
enum LinkChecker {
    private final class NoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }
    }
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.httpAdditionalHeaders = ["User-Agent": "\(AppInfo.agent) (link check)"]
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    /// HTTP status code, nil when this device is offline (which says nothing about the link), -1 when the server cannot be reached, -2 for plain HTTP links, which App Transport Security blocks outside the browser.
    static func status(of address: String) async -> Int? {
        guard let url = URL(string: address), url.scheme?.lowercased() == "https" else { return -2 }
        var request = URLRequest(url: url); request.httpMethod = "HEAD"
        guard let head = try? await code(for: request) else { return nil }
        // Many servers answer HEAD with an error, or not at all, for pages that open normally. Only a GET may call a link broken.
        guard needsGET(head) else { return head }
        var fallback = URLRequest(url: url); fallback.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        guard let answer = try? await self.code(for: fallback) else { return nil }
        if answer == unreachable { return head }
        // 416 refuses the one-byte range, for instance on an empty page: the address itself exists.
        return answer == 416 ? 200 : answer
    }
    private static let unreachable = -1
    static func needsGET(_ head: Int) -> Bool { head == unreachable || (head >= 400 && head != 429) }
    /// Returns as soon as the headers arrive, so a server that ignores the range never sends a whole file.
    private static func code(for request: URLRequest) async throws -> Int {
        do {
            let (bytes, response) = try await session.bytes(for: request)
            bytes.task.cancel()
            return (response as? HTTPURLResponse)?.statusCode ?? unreachable
        } catch let error as URLError where ![.cancelled, .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff].contains(error.code) {
            return unreachable
        }
    }
}

/// A small robots.txt reader (RFC 9309): user-agent groups, Allow/Disallow, `*` and `$`, longest match wins.
struct RobotsRules {
    private var rules: [(allow: Bool, pattern: String)] = []
    static let allowAll = RobotsRules()
    private init() {}

    init(_ text: String, agent: String = "iwebcrawler") {
        var groups: [(agents: [String], rules: [(Bool, String)])] = []
        var collectingAgents = false
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "user-agent":
                if !collectingAgents || groups.isEmpty { groups.append(([], [])) }
                groups[groups.count - 1].agents.append(value.lowercased()); collectingAgents = true
            case "allow", "disallow":
                collectingAgents = false
                guard !groups.isEmpty, !value.isEmpty else { continue }
                groups[groups.count - 1].rules.append((key == "allow", value))
            default: continue
            }
        }
        let specific = groups.filter { $0.agents.contains { $0 != "*" && agent.contains($0) } }
        let chosen = specific.isEmpty ? groups.filter { $0.agents.contains("*") } : specific
        rules = chosen.flatMap(\.rules).map { (allow: $0.0, pattern: $0.1) }
    }

    func allows(_ path: String) -> Bool {
        var best: (allow: Bool, length: Int)?
        for rule in rules where Self.matches(rule.pattern, path) {
            let length = rule.pattern.count
            if best == nil || length > best!.length || (length == best!.length && rule.allow) { best = (rule.allow, length) }
        }
        return best?.allow ?? true
    }
    private static func matches(_ pattern: String, _ path: String) -> Bool {
        let anchored = pattern.hasSuffix("$")
        let body = anchored ? String(pattern.dropLast()) : pattern
        let regex = "^" + body.components(separatedBy: "*").map(NSRegularExpression.escapedPattern).joined(separator: ".*") + (anchored ? "$" : "")
        return path.range(of: regex, options: .regularExpression) != nil
    }

    private static let session = URLSession(configuration: .ephemeral)
    /// Nil when the rules cannot be read for now (no network, server error): nothing may be followed, but it is worth asking again.
    static func fetch(host: String) async -> RobotsRules? {
        // App Transport Security blocks plain HTTP outside the browser, so the rules always come over HTTPS.
        guard let url = URL(string: "https://\(host)/robots.txt") else { return .allowAll }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue(AppInfo.agent, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: request),
              let code = (response as? HTTPURLResponse)?.statusCode else { return nil }
        if code >= 500 { return nil }
        guard code < 300 else { return .allowAll }
        return RobotsRules(String(decoding: data, as: UTF8.self))
    }
}
