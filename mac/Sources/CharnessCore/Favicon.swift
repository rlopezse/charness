// Site icons shown before https links in replies: which links get one, and where a page says its icon is. The
// fetching and caching is the app's (FaviconStore in the Charness target); this is the part that can be tested.

import Foundation

public enum Favicon {
    /// The site whose icon goes before a link: https only, and a real domain (no localhost, no IP address).
    public static func host(of link: String) -> String? {
        guard let url = URL(string: link), url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), host.contains("."),
              !host.hasSuffix(".local"), !host.hasSuffix(".localhost"),
              host.rangeOfCharacter(from: CharacterSet.letters) != nil,   // not 192.168.0.1
              !host.contains(":")                                       // not an IPv6 address
        else { return nil }
        return host
    }

    /// The icon a page's HTML names, as an https URL: `<link rel="icon" href=…>` (or "shortcut icon"), else an
    /// apple-touch-icon; SVG only if there's nothing else (not every Mac draws it).
    public static func iconURL(inHTML html: String, page: URL) -> URL? {
        let tagRE = try! NSRegularExpression(pattern: "<link\\b[^>]*>", options: [.caseInsensitive])
        let attrRE = try! NSRegularExpression(pattern: "([A-Za-z][A-Za-z0-9_-]*)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))")
        let ns = html as NSString
        var best: (rank: Int, url: URL)?
        for tag in tagRE.matches(in: html, range: NSRange(location: 0, length: min(ns.length, 200_000))) {
            var attrs: [String: String] = [:]
            let t = ns.substring(with: tag.range) as NSString
            for a in attrRE.matches(in: t as String, range: NSRange(location: 0, length: t.length)) {
                let name = t.substring(with: a.range(at: 1)).lowercased()
                for g in 2...4 where a.range(at: g).location != NSNotFound {
                    attrs[name] = t.substring(with: a.range(at: g))
                }
            }
            guard let rel = attrs["rel"]?.lowercased(), let href = attrs["href"], !href.isEmpty,
                  let url = URL(string: href.trimmingCharacters(in: .whitespaces), relativeTo: page)?.absoluteURL,
                  url.scheme?.lowercased() == "https" else { continue }
            let words = Set(rel.split(separator: " ").map(String.init))
            var rank: Int
            if words.contains("icon") { rank = 3 }
            else if words.contains("apple-touch-icon") { rank = 2 }
            else { continue }
            if url.path.lowercased().hasSuffix(".svg") || attrs["type"]?.lowercased().contains("svg") == true { rank = 1 }
            if best == nil || rank > best!.rank { best = (rank, url) }
        }
        return best?.url
    }
}
