import Foundation
import libxml2
import NaturalLanguage

/// Search public pages and extract short passages. No page scripts or subresources are loaded.
enum TenkunWeb {
    struct Page: Sendable {
        let title: String
        let url: URL
        let excerpt: String
    }

    private struct Hit: Sendable {
        let title: String
        let url: URL
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 8
        return URLSession(configuration: config, delegate: Redirects(), delegateQueue: nil)
    }()

    static func read(query: String, topic: String? = nil, excluding: Set<URL> = []) async -> [Page] {
        var search = URLComponents(string: "https://lite.duckduckgo.com/lite/")!
        search.queryItems = [.init(name: "q", value: query), .init(name: "kl", value: "jp-jp")]
        guard let url = search.url,
              let (data, response) = await html(at: url, limit: 256 * 1024),
              let hits = parse(data, encoding: response.textEncodingName, using: searchHits)
        else { return [] }

        // Leave room for independent sources when a site has several high-ranking results.
        var domains = Set<String>()
        let candidates = hits.filter {
            guard !excluding.contains($0.url), let host = $0.url.host else { return false }
            return domains.insert(host.removingWWW).inserted
        }
        let words = keywords(in: query)
        let subject = topic?.searchKey ?? ""
        return await withTaskGroup(of: (Int, Page?).self) { group in
            for (index, hit) in candidates.prefix(4).enumerated() {
                group.addTask { (index, await read(hit, words: words)) }
            }
            var pages: [(Int, Page)] = []
            for await (index, page) in group {
                guard let page, !excluding.contains(page.url) else { continue }
                if !subject.isEmpty, !(page.title + page.excerpt).searchKey.contains(subject) { continue }
                pages.append((index, page))
            }
            var seen = Set<URL>()
            return pages.sorted { $0.0 < $1.0 }.map(\.1).filter { seen.insert($0.url).inserted }
                .prefix(2).map { $0 }
        }
    }

    private static func read(_ hit: Hit, words: [String]) async -> Page? {
        guard let (data, response) = await html(at: hit.url, limit: 768 * 1024),
              let url = response.url.flatMap(publicURL),
              let excerpt = parse(data, encoding: response.textEncodingName, using: { excerpt(in: $0, words: words) }),
              !excerpt.isEmpty else { return nil }
        return Page(title: hit.title, url: url, excerpt: excerpt)
    }

    private static func html(at url: URL, limit: Int) async -> (Data, HTTPURLResponse)? {
        do {
            var request = URLRequest(url: url)
            request.setValue("text/html, application/xhtml+xml", forHTTPHeaderField: "Accept")
            request.setValue("ja, en;q=0.7", forHTTPHeaderField: "Accept-Language")
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  ["text/html", "application/xhtml+xml"].contains(http.mimeType),
                  http.url.flatMap(publicURL) != nil else { return nil }
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count == limit { break }
            }
            return (data, http)
        } catch {
            return nil
        }
    }

    private final class Redirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            guard let next = request.url.flatMap(TenkunWeb.publicURL),
                  next.host?.removingWWW == task.originalRequest?.url?.host?.removingWWW
            else { return nil }
            return request
        }
    }

    private static func publicURL(_ url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
              parts.scheme == "https", parts.user == nil, parts.password == nil, parts.port == nil,
              let host = parts.host?.lowercased(),
              host.range(of: #"^[a-z0-9-]+(?:\.[a-z0-9-]+)*\.[a-z][a-z0-9-]+$"#, options: .regularExpression) != nil
        else { return nil }
        let excluded = ["local", "localhost", "lan", "internal", "home", "arpa", "onion",
                        "wikipedia.org", "wikimedia.org", "wikidata.org"]
        guard !excluded.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { return nil }
        parts.fragment = nil
        return parts.url
    }

    // libxml2's HTML parser handles malformed markup and entities without rendering the page.
    private static func parse<T>(_ data: Data, encoding: String?, using read: (xmlNodePtr) -> T) -> T? {
        let options = HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue
        let document = data.withUnsafeBytes { bytes in
            htmlReadMemory(bytes.bindMemory(to: CChar.self).baseAddress, Int32(bytes.count), nil,
                           encoding ?? (String(data: data, encoding: .utf8) != nil ? "UTF-8" : nil), Int32(options))
        }
        guard let document else { return nil }
        defer { xmlFreeDoc(document) }
        guard let root = xmlDocGetRootElement(document) else { return nil }
        return read(root)
    }

    private static func visit(_ first: xmlNodePtr?, depth: Int = 0, _ body: (xmlNodePtr, String) -> Bool) {
        guard depth < 64 else { return }
        var current = first
        while let node = current {
            if node.pointee.type == XML_ELEMENT_NODE,
               let name = node.pointee.name, body(node, String(cString: name)) {
                visit(node.pointee.children, depth: depth + 1, body)
            }
            current = node.pointee.next
        }
    }

    private static func attribute(_ name: String, on node: xmlNodePtr) -> String? {
        guard let value = xmlGetProp(node, name) else { return nil }
        defer { xmlFree(value) }
        return String(cString: value)
    }

    private static func content(of node: xmlNodePtr) -> String {
        guard let value = xmlNodeGetContent(node) else { return "" }
        defer { xmlFree(value) }
        return String(cString: value).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func searchHits(in root: xmlNodePtr) -> [Hit] {
        var hits: [Hit] = []
        visit(root) { node, tag in
            guard tag == "a", attribute("class", on: node)?.split(separator: " ").contains("result-link") == true,
                  let href = attribute("href", on: node),
                  let link = URL(string: href, relativeTo: URL(string: "https://lite.duckduckgo.com"))?.absoluteURL
            else { return true }
            let destination: URL
            if link.host == "duckduckgo.com", link.path == "/l" || link.path == "/l/" {
                guard let value = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?
                    .first(where: { $0.name == "uddg" })?.value, let decoded = URL(string: value) else { return false }
                destination = decoded
            } else {
                destination = link
            }
            if let url = publicURL(destination) {
                hits.append(Hit(title: String(content(of: node).prefix(120)), url: url))
            }
            return false
        }
        return hits
    }

    private static func keywords(in query: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = query
        let words = tokenizer.tokens(for: query.startIndex..<query.endIndex).map { query[$0].lowercased() }
        return Array(Set(words.filter { $0.count > 1 && !["音楽", "公式", "music", "official"].contains($0) })).sorted()
    }

    private static func excerpt(in root: xmlNodePtr, words: [String]) -> String {
        let ignored: Set = ["script", "style", "nav", "footer", "aside", "noscript", "template", "svg", "form"]
        let blocks: Set = ["p", "li", "blockquote", "dd"]
        var passages: [String] = []
        var seen = Set<String>()
        visit(root) { node, tag in
            guard !ignored.contains(tag), attribute("hidden", on: node) == nil,
                  attribute("aria-hidden", on: node) != "true" else { return false }
            guard passages.count < 250 else { return false }
            if tag == "meta", let key = attribute("name", on: node) ?? attribute("property", on: node),
               ["description", "og:description"].contains(key),
               let text = attribute("content", on: node), seen.insert(text).inserted {
                passages.append(text)
            }
            if blocks.contains(tag) {
                let text = content(of: node)
                if text.count >= 40, seen.insert(text).inserted { passages.append(text) }
                return false
            }
            return true
        }
        let scored = passages.enumerated().map { index, text -> (index: Int, text: String, score: Int) in
            let lower = text.lowercased()
            let matches = words.filter { lower.contains($0) }.count
            let isLeadIn = ["この記事では", "本記事では", "当サイトは", "そこで今回は"].contains(where: text.hasPrefix)
            let score = matches * 24 + min(text.count, 210) / 5 - (isLeadIn ? 40 : 0)
            return (index, text, score)
        }
        let ranked = scored.sorted { $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score }
        return ranked.prefix(2).sorted { $0.index < $1.index }.map { String($0.text.prefix(210)) }.joined(separator: "\n")
    }
}

private extension String {
    var searchKey: String { lowercased().filter { $0.isLetter || $0.isNumber } }
    var removingWWW: String { hasPrefix("www.") ? String(dropFirst(4)) : self }
}
