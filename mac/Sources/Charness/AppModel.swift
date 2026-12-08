// The native screens' model: owns the API client and the live-event feed (CharnessCore/Client.swift, tested in
// core-checks) and does what the retired web UI (app.js) did with them — refreshState, openThread, send, approvals — plus
// the UI-only state (drawer, collapsed projects, attachments, toast). The views in this folder only draw it.

#if canImport(SwiftUI) && canImport(AppKit)
import AppKit
import SwiftUI
import CharnessCore

/// Live events arrive on a background thread; they are queued here in order and applied on the main thread in
/// small batches (a streaming answer sends many tiny events).
final class EventInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [JSONValue] = []
    private var scheduled = false

    /// True when the caller should schedule a drain.
    func push(_ v: JSONValue) -> Bool {
        lock.lock(); defer { lock.unlock() }
        items.append(v)
        if scheduled { return false }
        scheduled = true
        return true
    }

    func drain() -> [JSONValue] {
        lock.lock(); defer { lock.unlock() }
        scheduled = false
        let out = items
        items = []
        return out
    }
}

struct Attachment: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let name: String
    let size: Int
}

enum DrawerTab: String { case changes, network }

enum DiffState: Equatable {
    case idle
    case loading
    case failed(String)
    case notRepo
    case loaded(status: String, diff: String, truncated: Bool)
}

@MainActor
final class AppModel: ObservableObject {
    static let maxFileBytes = 25 * 1024 * 1024   // same limits as the server (Uploads.swift)
    static let maxFiles = 10

    let api: APIClient
    private let token: String
    private var stream: EventStream?
    private let inbox = EventInbox()
    private var connectedOnce = false
    private var toastSerial = 0

    @Published private(set) var s = ClientState()
    @Published private(set) var ready = false
    /// Everything the first screen needs has loaded (projects, threads, the last open thread): the launch screen
    /// gives way to the UI. Also set after 15 s whatever happens, so a hang never leaves the launch screen up.
    @Published private(set) var launched = false
    @Published var drawer: DrawerTab?
    @Published var collapsed = Set<String>()
    /// The sidebar's "Settled" section is open (closed by default).
    @Published var settledOpen = false
    /// Light or dark, as picked with the toolbar's sun / moon button: true dark, false light, nil as macOS is set.
    /// Kept in UserDefaults ("CharnessAppearance": "dark" or "light").
    @Published private(set) var darkMode: Bool? = AppModel.savedDarkMode
    /// ⌘K: the search panel is open, and what it found for what's typed (recent threads when nothing is).
    @Published var searchOpen = false
    @Published private(set) var searchResults: [ThreadSearch.Hit] = []
    @Published private(set) var searchDone = false
    private var searchSerial = 0
    /// Each project's git branch ("main", "detached at 1a2b3c4"); no entry for a folder that isn't a repository.
    @Published private(set) var branches: [String: String] = [:]
    /// The thread highlighted in the sidebar; set at once on a click, before the thread has loaded.
    @Published var selection: String?
    /// The live feed has connected at least once (so a drop shows "Reconnecting…", the first connect doesn't).
    @Published private(set) var everConnected = false
    @Published var attachments: [Attachment] = []
    @Published var draft = ""
    @Published var openTools = Set<String>()
    @Published private(set) var toast: String?
    @Published private(set) var uploading: String?
    @Published private(set) var diff = DiffState.idle
    /// Bumped when what the open thread shows changes (to follow the bottom while it streams).
    @Published private(set) var contentVersion = 0
    /// Bumped to jump to the bottom whatever the scroll position (opening a thread, a new approval card).
    @Published private(set) var scrollRequest = 0
    /// Bumped when you send a message: the conversation puts it at the top and lets the reply grow below it.
    @Published private(set) var sentRequest = 0
    /// Bumped to put the cursor in the message box.
    @Published private(set) var focusRequest = 0

    init(port: Int, token: String) {
        api = APIClient(port: port)
        self.token = token
        // "Claude finished" notifications; clicking one opens its thread
        Notifier.shared.setUp()
        Notifier.shared.onOpen = { [weak self] id in self?.openThread(id) }
        // back in Charness: you may have switched branch in a terminal meanwhile
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refreshBranches() }
        }
    }

    /// A notification for each turn that ended in a thread you aren't looking at (Charness in the background, or
    /// another thread open).
    private func notifyFinished(_ threadIds: [String]) {
        for id in threadIds {
            if NSApp.isActive && s.current?.thread.id == id { continue }
            let thread = s.threads.first { $0.id == id }
            let project = s.projects.first { $0.id == thread?.projectId }
            let notice = ClientText.finishedNotice(threadTitle: thread?.title ?? "", projectName: project?.name ?? "")
            Notifier.shared.post(threadId: id, title: notice.title, body: notice.body)
        }
    }

    /// Approvals already announced (the same request can arrive twice).
    private var announcedPerms = Set<String>()

    /// A notification for each approval Claude asks for in a thread you aren't looking at.
    private func notifyApprovals(_ perms: [PendingPermission]) {
        for p in perms where announcedPerms.insert(p.id).inserted {
            if NSApp.isActive && s.current?.thread.id == p.threadId { continue }
            let thread = s.threads.first { $0.id == p.threadId }
            let project = s.projects.first { $0.id == thread?.projectId }
            let notice = ClientText.approvalNotice(threadTitle: thread?.title ?? "", projectName: project?.name ?? "",
                                                   tool: p.tool, input: p.input)
            Notifier.shared.post(threadId: p.threadId, title: notice.title, body: notice.body)
        }
    }

    /// Asks for every project's git branch, in one request: at start and whenever the projects change, when
    /// Charness comes back to the front, and when a turn ends (Claude may have switched branch).
    func refreshBranches() {
        let api = self.api
        background({ try api.request("GET", "/api/branches") }, failed: { _ in }) { [weak self] v in
            guard let self else { return }
            var next: [String: String] = [:]
            for (id, b) in (v.objectValue?["branches"]?.objectValue ?? JSONObject()).entries {
                if let b = b.stringValue { next[id] = b }
            }
            if next != branches { branches = next }
        }
    }

    // MARK: running work off the main thread

    /// Runs `work` in the background; `done` gets its result on the main thread, errors become a toast.
    private func background<T>(_ work: @escaping @Sendable () async throws -> T, failed: (@MainActor (Error) -> Void)? = nil,
                               done: @escaping @MainActor (T) -> Void) {
        let model = self
        Task.detached(priority: .userInitiated) {
            do {
                let value = try await work()
                await MainActor.run { done(value) }
            } catch {
                await MainActor.run {
                    if let failed { failed(error) } else { model.showToast("\(error)") }
                }
            }
        }
    }

    func showToast(_ text: String) {
        toastSerial += 1
        let mine = toastSerial
        toast = text
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            if self?.toastSerial == mine { self?.toast = nil }
        }
    }

    func dismissToast() { toast = nil }

    // MARK: start / stop

    func start() {
        let api = self.api, token = self.token
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            self?.launched = true
        }
        background({ () -> JSONValue in
            try api.login(token: token)
            return try api.request("GET", "/api/state")
        }, failed: { [weak self] e in
            self?.ready = true
            self?.launched = true
            self?.showToast("\(e)")
        }) { [weak self] state in
            guard let self else { return }
            s.applyState(state)
            ready = true
            refreshBranches()
            let last = UserDefaults.standard.string(forKey: "CharnessLastThread")
            let pick = s.threads.first { $0.id == last } ?? s.threads.max { $0.updatedAt < $1.updatedAt }
            // on launch every project is folded, but the one holding the thread you had open last
            collapsed = Set(s.projects.map(\.id)).subtracting([pick?.projectId].compactMap { $0 })
            if let pick { openThread(pick.id, then: { [weak self] in self?.launched = true }) } else { launched = true }
            startStream()
        }
    }

    func stop() {
        stream?.stop()
        stream = nil
    }

    private func startStream() {
        let inbox = self.inbox
        let st = EventStream(client: api, onEvent: { [weak self] ev in
            if inbox.push(ev) {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 30_000_000)
                    self?.drainEvents()
                }
            }
        }, onConnection: { [weak self] up in
            Task { @MainActor [weak self] in self?.connectionChanged(up) }
        })
        stream = st
        st.start()
    }

    private func connectionChanged(_ up: Bool) {
        s.connected = up
        guard up else { return }
        everConnected = true
        if connectedOnce { resync() }   // events may have been missed while it was down
        connectedOnce = true
    }

    /// Re-reads everything (after a reconnect, or View ▸ Reload).
    func resync() {
        refreshState()
        if let id = s.current?.thread.id { openThread(id, keepScroll: true) }
    }

    private func drainEvents() {
        let events = inbox.drain()
        guard !events.isEmpty else { return }
        let openId = s.current?.thread.id
        var changed = false
        var jump = false
        var refresh = false
        var endedTurn = false
        var finished: [String] = []
        var asking: [PendingPermission] = []
        var next = s
        for ev in events {
            let o = ev.objectValue ?? JSONObject()
            let threadId = o["threadId"]?.stringValue ?? o["perm"]?.objectValue?["threadId"]?.stringValue
            if next.handle(ev) == .refreshState { refresh = true }
            if let openId, threadId == openId { changed = true }
            if o["type"] == "perm", threadId == openId { jump = true }
            if o["type"] == "perm_done" { changed = true }
            if o["type"] == "perm", let raw = o["perm"]?.objectValue { asking.append(PendingPermission(raw: raw)) }
            if o["type"] == "busy", o["busy"] == false {
                endedTurn = true                                  // Claude may have switched branch
                if let threadId { finished.append(threadId) }
            }
        }
        s = next
        if changed { contentVersion += 1 }
        if jump { scrollRequest += 1 }
        if refresh { refreshState() }
        if endedTurn { refreshBranches() }
        notifyFinished(finished)
        notifyApprovals(asking)
    }

    // MARK: data flow (app.js)

    func refreshState() {
        let api = self.api
        background({ try api.request("GET", "/api/state") }) { [weak self] v in
            guard let self else { return }
            let before = s.current?.thread.id
            s.applyState(v)
            if before != nil && s.current == nil { contentVersion += 1; selection = nil }
            refreshBranches()
        }
    }

    /// Loads a thread; `then` runs once it has loaded (or failed to).
    func openThread(_ id: String, keepScroll: Bool = false, then: (@MainActor () -> Void)? = nil) {
        selection = id
        let api = self.api
        background({ try api.request("GET", "/api/threads/\(id)") }, failed: { [weak self] e in
            defer { then?() }
            guard let self else { return }
            if selection == id { selection = s.current?.thread.id }   // don't stay on "Loading…"
            showToast("\(e)")
        }) { [weak self] v in
            defer { then?() }
            guard let self else { return }
            let switching = s.current?.thread.id != id
            s.applyThread(v)
            UserDefaults.standard.set(id, forKey: "CharnessLastThread")
            if switching {
                attachments = []         // picked files belong to the thread they were picked in
                if drawer == .changes { loadDiff() }
            }
            contentVersion += 1
            if !keepScroll { scrollRequest += 1; focusRequest += 1 }
        }
    }

    func newThread(_ projectId: String) {
        let api = self.api
        background({ try api.request("POST", "/api/threads", ["projectId": .string(projectId)]) }) { [weak self] t in
            guard let self, let id = t.text("id").nilIfEmpty else { return }
            collapsed.remove(projectId)
            refreshState()
            openThread(id)
        }
    }

    /// ⌘N: a new thread in the open thread's project (or the first project).
    /// ⌃Tab / ⌃⇧Tab: the next or previous thread in the sidebar's order (wrapping around), its project unfolded.
    func selectAdjacentThread(_ step: Int) {
        guard let id = ClientText.adjacentThread(in: s.threadOrder, from: s.current?.thread.id ?? selection, step: step),
              id != s.current?.thread.id else { return }
        if let pid = s.threads.first(where: { $0.id == id })?.projectId, collapsed.contains(pid) {
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { _ = collapsed.remove(pid) }
        }
        openThread(id)
    }

    // MARK: light / dark

    static var savedDarkMode: Bool? {
        switch UserDefaults.standard.string(forKey: "CharnessAppearance") {
        case "dark": return true
        case "light": return false
        default: return nil
        }
    }

    /// The saved choice applied to the whole app (at launch, before the window shows, and after each change).
    /// Every Theme color has a light and a dark value, so everything follows.
    static func applyAppearance(_ dark: Bool?) {
        NSApp.appearance = dark.map { NSAppearance(named: $0 ? .darkAqua : .aqua) } ?? nil
    }

    /// The sun / moon button: from what the app shows now (macOS's choice, if none was picked) to the other one.
    func toggleAppearance() {
        let nowDark = darkMode ?? (NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        setAppearance(!nowDark)
    }

    /// nil: follow macOS again.
    func setAppearance(_ dark: Bool?) {
        darkMode = dark
        if let dark { UserDefaults.standard.set(dark ? "dark" : "light", forKey: "CharnessAppearance") }
        else { UserDefaults.standard.removeObject(forKey: "CharnessAppearance") }
        AppModel.applyAppearance(dark)
    }

    // MARK: ⌘K search

    func openSearch() {
        searchResults = []
        searchDone = false
        searchOpen = true
        search("")
    }

    func closeSearch() {
        searchOpen = false
        searchSerial += 1   // a search still on its way is dropped
    }

    /// Searches as the user types: waits a moment for the next key, and only the latest answer is shown.
    func search(_ query: String) {
        searchSerial += 1
        let mine = searchSerial
        let enc = query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        let api = self.api
        Task { @MainActor [weak self] in
            if !enc.isEmpty { try? await Task.sleep(nanoseconds: 120_000_000) }
            guard let self, mine == self.searchSerial else { return }
            self.background({ try api.request("GET", "/api/search?q=\(enc)") }, failed: { _ in }) { [weak self] v in
                guard let self, mine == self.searchSerial else { return }
                searchResults = (v.objectValue?["results"]?.arrayValue ?? []).map(ThreadSearch.Hit.init(raw:))
                searchDone = true
            }
        }
    }

    /// Opens a thread picked in the search: its project unfolded, or the Settled section open if it's settled.
    func openSearchHit(_ hit: ThreadSearch.Hit) {
        closeSearch()
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            if hit.archived { settledOpen = true } else { collapsed.remove(hit.projectId) }
        }
        openThread(hit.threadId)
    }

    /// Pins a project to the top of the sidebar, or unpins it.
    func setPinned(_ projectId: String, _ pinned: Bool) {
        let api = self.api
        background({ try api.request("PATCH", "/api/projects/\(projectId)", ["pinned": .bool(pinned)]) }) { _ in }
    }

    /// Settles a thread (out of its project's list, kept under "Settled" at the bottom of the sidebar) or brings
    /// it back. Stored as `archived`.
    func setArchived(_ id: String, _ archived: Bool) {
        let api = self.api
        background({ try api.request("PATCH", "/api/threads/\(id)", ["archived": .bool(archived)]) }) { _ in }
    }

    func newThreadHere() {
        if let p = s.current?.thread.projectId ?? s.projects.first?.id { newThread(p) }
    }

    func addProject(_ path: String) {
        let path = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return }
        let api = self.api
        background({ try api.request("POST", "/api/projects", ["path": .string(path)]) }) { [weak self] p in
            guard let self, let id = p.text("id").nilIfEmpty else { return }
            newThread(id)
        }
    }

    /// Asks for a folder and adds it as a project.
    func chooseProjectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Add Project"
        panel.message = "Choose the folder Claude will work in"
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] r in
            if r == .OK, let url = panel.url { self?.addProject(url.path) }
        }
        if let w = NSApp.keyWindow ?? NSApp.mainWindow { panel.beginSheetModal(for: w, completionHandler: finish) } else { finish(panel.runModal()) }
    }

    func deleteProject(_ id: String) {
        let api = self.api
        background({ try api.request("DELETE", "/api/projects/\(id)") }) { [weak self] _ in self?.refreshState() }
    }

    func deleteThread(_ id: String) {
        let api = self.api
        background({ try api.request("DELETE", "/api/threads/\(id)") }) { [weak self] _ in self?.refreshState() }
    }

    /// Renames a thread, with the name tidied as the server does (ClientText.threadTitle); nothing left keeps it.
    func renameThread(_ id: String, _ title: String) {
        guard let title = ClientText.threadTitle(title),
              title != s.threads.first(where: { $0.id == id })?.title else { return }
        let api = self.api
        background({ try api.request("PATCH", "/api/threads/\(id)", ["title": .string(title)]) }) { [weak self] _ in self?.refreshState() }
    }

    func patchThread(_ fields: JSONObject) {
        guard let id = s.current?.thread.id else { return }
        let api = self.api
        background({ try api.request("PATCH", "/api/threads/\(id)", .object(fields)) }) { [weak self] _ in self?.refreshState() }
    }

    // MARK: composer

    /// A thread was picked (or is being reopened at launch) and hasn't loaded yet.
    var loadingThread: Bool { selection != nil && selection != s.current?.thread.id }

    var isBusy: Bool { s.current.map { s.busy.contains($0.thread.id) } ?? false }

    var canSend: Bool {
        s.current != nil && uploading == nil
            && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
    }

    func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.resolvesAliases = true
        panel.prompt = "Attach"
        panel.message = "Choose files to attach to your message"
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] r in
            if r == .OK { self?.attach(panel.urls) }
        }
        if let w = NSApp.keyWindow ?? NSApp.mainWindow { panel.beginSheetModal(for: w, completionHandler: finish) } else { finish(panel.runModal()) }
    }

    func attach(_ urls: [URL]) {
        var skipped: [String] = []
        for url in urls {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            let name = url.lastPathComponent
            if size > Self.maxFileBytes { skipped.append("\(name) is larger than 25 MB") }
            else if attachments.count >= Self.maxFiles { skipped.append("at most \(Self.maxFiles) files per message") }
            else { attachments.append(Attachment(url: url, name: name, size: size)) }
        }
        if !skipped.isEmpty {
            var seen = Set<String>()
            showToast("Not attached: " + skipped.filter { seen.insert($0).inserted }.joined(separator: "; "))
        }
        focusRequest += 1
    }

    /// Files dropped on the conversation: attached to the message, as "Attach files…" does. Folders can't be.
    @discardableResult
    func dropFiles(_ urls: [URL]) -> Bool {
        guard s.current != nil, uploading == nil else { return false }
        let isFolder = { (u: URL) in (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        let files = urls.filter { $0.isFileURL && !isFolder($0) }
        if files.count < urls.count {
            showToast("Folders can't be attached (drop a folder on the sidebar to add it as a project)")
        }
        guard !files.isEmpty else { return false }
        attach(files)
        return true
    }

    /// A picture pasted into the message box (a screenshot, say): saved as a PNG in a private temporary folder
    /// (0700, files 0600) and attached like a dropped file. True when the paste was handled (even if it failed).
    @discardableResult
    func pasteImage(_ png: Data) -> Bool {
        guard s.current != nil, uploading == nil else { return false }
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("Charness pasted", isDirectory: true)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
            let base = "Pasted image \(f.string(from: Date()))"
            var url = dir.appendingPathComponent(base + ".png")
            var n = 2
            while fm.fileExists(atPath: url.path) {
                url = dir.appendingPathComponent("\(base) \(n).png")
                n += 1
            }
            try png.write(to: url, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            attach([url])
        } catch {
            showToast("Couldn't paste the image: \(error.localizedDescription)")
        }
        return true
    }

    func removeAttachment(_ a: Attachment) { attachments.removeAll { $0.id == a.id } }

    /// Send (or Stop while Claude works), as onSendClick() in app.js.
    /// Whether the open thread has a conversation Claude Code could compact.
    var canCompact: Bool {
        guard let t = s.current?.thread else { return false }
        return !(t.sessionId ?? "").isEmpty && !s.busy.contains(t.id) && uploading == nil
    }

    /// Has Claude Code replace the thread's history with a summary (its /compact command), so the messages after
    /// it send much less context. The draft and attachments are left alone.
    func compact() {
        guard canCompact, let tid = s.current?.thread.id else { return }
        let api = self.api
        sentRequest += 1
        background({ try api.request("POST", "/api/threads/\(tid)/send", ["text": "/compact"]) },
                   failed: { [weak self] e in self?.showToast("\(e)") }) { _ in }
    }

    func sendOrStop() {
        guard let t = s.current?.thread, uploading == nil else { return }
        let api = self.api, tid = t.id
        if s.busy.contains(tid) {
            background({ try api.request("POST", "/api/threads/\(tid)/stop") }) { _ in }
            return
        }
        // one line: tabs, line breaks and extra spaces become one space (code between ``` fences kept as typed)
        let text = ClientText.tidyMessage(draft)
        let files = attachments
        guard !text.isEmpty || !files.isEmpty else { return }
        draft = ""
        attachments = []
        sentRequest += 1
        if !files.isEmpty { uploading = "Uploading 1/\(files.count)…" }
        let model = self
        background({ () async throws -> Void in
            var names: [JSONValue] = []
            for (i, f) in files.enumerated() {
                await MainActor.run { model.uploading = "Uploading \(i + 1)/\(files.count)…" }
                let bytes: [UInt8]
                do { bytes = [UInt8](try Data(contentsOf: f.url)) } catch {
                    throw APIError(status: 0, message: "\(f.name): can't read the file (\(error.localizedDescription))")
                }
                let r = try api.upload(threadId: tid, name: f.name, bytes: bytes)
                names.append(.string(r.text("name")))
            }
            var body: JSONObject = ["text": .string(text)]
            if !names.isEmpty { body["files"] = .array(names) }
            try api.request("POST", "/api/threads/\(tid)/send", .object(body))
        }, failed: { [weak self] e in
            guard let self else { return }
            uploading = nil
            if draft.isEmpty { draft = text }          // give the message back so nothing is lost
            if attachments.isEmpty { attachments = files }
            showToast("\(e)")
        }) { [weak self] _ in
            self?.uploading = nil
        }
    }

    // MARK: approvals, network, changes

    func answer(_ p: PendingPermission, allow: Bool) {
        var next = s
        next.handle(["type": "perm_done", "id": .string(p.id)])   // hide the card at once, like app.js
        s = next
        contentVersion += 1
        let api = self.api
        background({ try api.request("POST", "/api/permissions/\(p.id)", ["allow": .bool(allow)]) }) { _ in }
    }

    func allowHost(_ entry: String) {
        let api = self.api
        background({ try api.request("POST", "/api/net/allow", ["host": .string(entry)]) }) { [weak self] r in
            guard let self else { return }
            var next = s
            next.handle(["type": "allow", "allow": r.objectValue?["allow"] ?? .array([])])
            s = next
        }
    }

    func toggleDrawer(_ tab: DrawerTab) {
        drawer = drawer == tab ? nil : tab
        if drawer == .changes { loadDiff() }
    }

    func loadDiff() {
        guard let id = s.current?.thread.id else { diff = .idle; return }
        diff = .loading
        let api = self.api
        background({ try api.request("GET", "/api/threads/\(id)/diff") }, failed: { [weak self] e in
            self?.diff = .failed("\(e)")
        }) { [weak self] v in
            guard let self, s.current?.thread.id == id else { return }
            let o = v.objectValue ?? JSONObject()
            if o["isRepo"] != true { diff = .notRepo; return }
            diff = .loaded(status: v.text("status"), diff: v.text("diff"), truncated: o["truncated"] == true)
        }
    }

    func toggleTool(_ id: String) {
        if openTools.contains(id) { openTools.remove(id) } else { openTools.insert(id) }
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
#endif
