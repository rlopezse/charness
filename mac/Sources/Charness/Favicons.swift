// Site icons before https links in replies (FlowText). Each icon is asked of the linked site itself (its
// /favicon.ico, or the icon its home page names), never of a third-party service, with no cookies, a 5-second limit
// and a size cap; it's remembered on disk (and a site without one is remembered too, for a week), so a site is
// asked about once. Which links qualify, and reading a page for its icon, are CharnessCore's Favicon.

import AppKit
import CharnessCore

@MainActor
final class FaviconStore: ObservableObject {
    static let shared = FaviconStore()

    /// Bumped when an icon arrives, so the texts waiting for it are drawn again.
    @Published private(set) var version = 0

    private var images: [String: NSImage] = [:]
    private var missing: Set<String> = []
    private var pending: Set<String> = []

    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 5
        c.timeoutIntervalForResource = 8
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    private let dir: URL? = {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let d = caches.appendingPathComponent("local.charness.app/favicons", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    /// The site's icon if it's here already; if not, it's fetched (once) and `version` changes when it arrives.
    func image(for host: String) -> NSImage? {
        if let i = images[host] { return i }
        if missing.contains(host) || pending.contains(host) { return nil }
        if let file = dir?.appendingPathComponent(host), let data = try? Data(contentsOf: file) {
            if data.isEmpty {
                let date = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
                if let date, Date().timeIntervalSince(date) < 7 * 86_400 {
                    missing.insert(host)
                    return nil
                }
            } else if let img = NSImage(data: data) {
                images[host] = img
                return img
            }
        }
        fetch(host)
        return nil
    }

    func has(_ host: String) -> Bool { images[host] != nil }

    private func fetch(_ host: String) {
        pending.insert(host)
        let session = self.session
        Task {
            let data = await FaviconStore.download(host, session)
            self.finish(host, data)
        }
    }

    private func finish(_ host: String, _ data: Data?) {
        pending.remove(host)
        let file = dir?.appendingPathComponent(host)
        if let data, let img = NSImage(data: data) {
            images[host] = img
            if let file { try? data.write(to: file) }
            version += 1
        } else {
            missing.insert(host)
            if let file { try? Data().write(to: file) }   // remembered as having none
        }
    }

    /// /favicon.ico, else the icon the home page names. Nil if neither is a picture this Mac can draw.
    nonisolated static func download(_ host: String, _ session: URLSession) async -> Data? {
        func get(_ url: URL, max: Int) async -> Data? {
            guard url.scheme == "https", let r = try? await session.data(from: url),
                  let http = r.1 as? HTTPURLResponse, http.statusCode == 200, !r.0.isEmpty, r.0.count <= max else { return nil }
            return r.0
        }
        guard let root = URL(string: "https://\(host)/") else { return nil }
        if let d = await get(root.appendingPathComponent("favicon.ico"), max: 300_000), NSImage(data: d) != nil { return d }
        guard let html = await get(root, max: 1_000_000),
              let page = String(data: html, encoding: .utf8) ?? String(data: html, encoding: .isoLatin1),
              let icon = Favicon.iconURL(inHTML: page, page: root),
              let d = await get(icon, max: 300_000), NSImage(data: d) != nil else { return nil }
        return d
    }
}
