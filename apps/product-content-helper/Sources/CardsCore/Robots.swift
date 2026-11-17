import Foundation

public struct RobotsPolicy {
    private struct Group {
        var agents: [String] = []
        var rules: [(allow: Bool, pattern: String)] = []
        var delay: Double?
        var hasDirectives = false
    }
    private var rules: [(allow: Bool, pattern: String)] = []
    public private(set) var crawlDelay: Double = 1.1
    public private(set) var sitemaps: [String] = []

    public init(_ text: String) {
        var groups: [Group] = []; var group = Group()
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.components(separatedBy: "#")[0].trimmingCharacters(in: .whitespaces)
            guard let separator = line.firstIndex(of: ":") else { continue }
            let key = line[..<separator].lowercased()
            let value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "user-agent":
                if group.hasDirectives { groups.append(group); group = Group() }
                group.agents.append(value.lowercased())
            case "allow", "disallow":
                group.hasDirectives = true
                if !value.isEmpty { group.rules.append((key == "allow", value)) }
            case "crawl-delay":
                group.hasDirectives = true
                if let delay = Double(value), delay.isFinite, delay >= 0 { group.delay = delay }
            case "sitemap": sitemaps.append(value)
            default: break
            }
        }
        groups.append(group)
        let specific = groups.filter { $0.agents.contains(where: { $0.contains("productcards") }) }
        let selected = specific.isEmpty ? groups.filter { $0.agents.contains("*") } : specific
        rules = selected.flatMap(\.rules)
        crawlDelay = max(1.1, selected.compactMap(\.delay).max() ?? 1.1)
    }

    public func allows(_ url: URL) -> Bool {
        let path = url.percentEncodedPathAndQuery
        var best: (length: Int, allow: Bool)?
        for rule in rules {
            let anchored = rule.pattern.hasSuffix("$")
            let body = anchored ? String(rule.pattern.dropLast()) : rule.pattern
            let pattern = "^" + body.components(separatedBy: "*")
                .map(NSRegularExpression.escapedPattern(for:)).joined(separator: ".*") + (anchored ? "$" : "")
            guard path.range(of: pattern, options: .regularExpression) != nil else { continue }
            let length = body.filter { $0 != "*" }.count
            if best == nil || length > best!.length || length == best!.length && rule.allow {
                best = (length, rule.allow)
            }
        }
        return best?.allow ?? true
    }
}

private extension URL {
    var percentEncodedPathAndQuery: String {
        guard let components = URLComponents(url: self, resolvingAgainstBaseURL: true) else { return path }
        return components.percentEncodedPath + (components.percentEncodedQuery.map { "?" + $0 } ?? "")
    }
}
