// The native window, built from the standard Mac pieces (macOS 14): a split view with the projects and threads
// in a sidebar list, the conversation with its message box (and the thread's model and mode under it) as the
// detail, and the Changes / Network panels in an inspector opened from the toolbar. Ported from the retired web UI.

#if canImport(SwiftUI) && canImport(AppKit)
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import CharnessCore

struct RootView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        NavigationSplitView {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 220, ideal: 270, max: 400)
        } detail: {
            DetailView(model: model)
        }
        .font(Theme.font(Theme.uiSize))
        .foregroundStyle(Theme.text)
        .tint(Theme.accent)
        .overlay(alignment: .bottom) {
            if let t = model.toast {
                Text(t)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
                    .padding(.bottom, 96)
                    .onTapGesture { model.dismissToast() }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.toast)
        .overlay {
            if model.searchOpen { SearchPanel(model: model) }
        }
    }
}

// MARK: - ⌘K search

/// Finds a thread by its title or by what was said in it: a box over the window, as Spotlight or the Claude
/// app's search. ↑ ↓ pick, ↩ opens, esc or a click outside closes. With nothing typed it lists recent threads.
struct SearchPanel: View {
    @ObservedObject var model: AppModel
    @State private var query = ""
    @State private var picked = 0
    @FocusState private var focused: Bool

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.12)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { model.closeSearch() }
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(Theme.secondaryText)
                    TextField("Search threads", text: $query)
                        .textFieldStyle(.plain)
                        .font(Theme.font(Theme.uiSize + 2))
                        .focused($focused)
                        .onSubmit { openPicked() }
                        .onKeyPress(.downArrow) { move(1); return .handled }
                        .onKeyPress(.upArrow) { move(-1); return .handled }
                        .onKeyPress(.escape) { model.closeSearch(); return .handled }
                        .onExitCommand { model.closeSearch() }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                Rectangle().fill(Theme.border).frame(height: 1)
                results
            }
            .frame(width: 580)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.chat))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.border))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 24, y: 8)
            .padding(.top, 70)
        }
        .onAppear { focused = true }
        .onChange(of: query) { _, q in
            picked = 0
            model.search(q)
        }
        .onChange(of: model.searchResults) { _, r in picked = min(picked, max(r.count - 1, 0)) }
    }

    @ViewBuilder private var results: some View {
        let hits = model.searchResults
        if hits.isEmpty {
            Text(!model.searchDone ? " " : query.trimmingCharacters(in: .whitespaces).isEmpty ? "No threads yet" : "No threads match")
                .foregroundStyle(Theme.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
        } else {
            ScrollViewReader { proxy in
                // as tall as its rows, up to 380 points; past that it scrolls
                ViewThatFits(in: .vertical) {
                    list(hits)
                    ScrollView { list(hits) }
                }
                .frame(maxHeight: 380)
                .onChange(of: picked) { _, i in
                    if hits.indices.contains(i) { proxy.scrollTo(hits[i].threadId) }
                }
            }
        }
    }

    private func list(_ hits: [ThreadSearch.Hit]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(query.trimmingCharacters(in: .whitespaces).isEmpty ? "Recent" : "Threads")
                .font(Theme.font(11.5, weight: .semibold))
                .foregroundStyle(Theme.secondaryText)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
            ForEach(Array(hits.enumerated()), id: \.element.threadId) { i, hit in
                SearchRow(hit: hit, projectName: projectName(hit.projectId), words: ThreadSearch.words(query),
                          picked: i == picked)
                    .id(hit.threadId)
                    .contentShape(Rectangle())
                    .onTapGesture { model.openSearchHit(hit) }
                    .onHover { if $0 { picked = i } }
            }
        }
        .padding(6)
    }

    private func projectName(_ id: String) -> String { model.s.projects.first { $0.id == id }?.name ?? "" }

    private func move(_ step: Int) {
        let n = model.searchResults.count
        guard n > 0 else { return }
        picked = (picked + step + n) % n
    }

    private func openPicked() {
        let hits = model.searchResults
        if hits.indices.contains(picked) { model.openSearchHit(hits[picked]) }
    }
}

/// One thread found: its project's badge, its title (the words typed in bold), the project's name, and under it
/// the line of the conversation that matched.
struct SearchRow: View {
    let hit: ThreadSearch.Hit
    let projectName: String
    let words: [String]
    let picked: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            ProjectBadge(name: projectName)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(Self.marked(hit.title.isEmpty ? "Untitled" : hit.title, words))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if hit.archived {
                        Text("Settled")
                            .font(Theme.font(10.5, weight: .medium))
                            .foregroundStyle(Theme.secondaryText)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Theme.code))
                    }
                    Spacer(minLength: 8)
                    Text(projectName)
                        .font(Theme.font(Theme.uiSize - 1))
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                }
                if let snippet = hit.snippet {
                    Text(Self.marked(snippet, words))
                        .font(Theme.font(Theme.uiSize - 1))
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(2)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(picked ? Theme.threadActive : Color.clear))
    }

    /// The text with every place a typed word appears in semibold and the main text color.
    static func marked(_ text: String, _ words: [String]) -> AttributedString {
        var out = AttributedString(text)
        for w in words where !w.isEmpty {
            var from = text.startIndex
            while from < text.endIndex, let r = text.range(of: w, options: [.caseInsensitive, .diacriticInsensitive], range: from..<text.endIndex) {
                if let ar = Range(NSRange(r, in: text), in: out) {
                    out[ar][AttributeScopes.SwiftUIAttributes.FontAttribute.self] = .system(size: Theme.uiSize, weight: .semibold)
                    out[ar][AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = Theme.text
                }
                from = r.upperBound
            }
        }
        return out
    }
}

// MARK: - sidebar

private enum DeleteTarget {
    case project(id: String, name: String)
    case thread(id: String, title: String)
}

struct SidebarView: View {
    @ObservedObject var model: AppModel
    @State private var confirm: DeleteTarget?
    @State private var renaming: ChatThread?
    @State private var newTitle = ""

    var body: some View {
        List {
            // the list's heading, lined up with the project badges; on its right, fold or unfold every project
            let ids = Set(model.s.projects.map(\.id))
            let anyOpen = !ids.isSubset(of: model.collapsed)
            HStack(spacing: 4) {
                Text("Projects")
                    .font(Theme.font(12, weight: .semibold))
                Spacer(minLength: 4)
                if !model.s.threads.isEmpty {
                    Button { model.openSearch() } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 16, height: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Search threads (⌘K)")
                }
                Button { model.chooseProjectFolder() } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Add a project: choose a folder for Claude to work in (or drop one on the sidebar)")
                if !ids.isEmpty {
                    Button {
                        var t = Transaction()
                        t.disablesAnimations = true
                        withTransaction(t) {
                            if anyOpen { model.collapsed.formUnion(ids) } else { model.collapsed.subtract(ids) }
                        }
                    } label: {
                        Image(systemName: anyOpen ? "rectangle.compress.vertical" : "rectangle.expand.vertical")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 16, height: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(anyOpen ? "Fold all projects" : "Unfold all projects")
                }
            }
            .foregroundStyle(Theme.secondaryText)
            .padding(.leading, 8)
            .padding(.trailing, 8)
            .padding(.top, 2)
                .listRowInsets(EdgeInsets(top: 3, leading: 0, bottom: 3, trailing: 0))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            if model.ready && model.s.projects.isEmpty {
                Text("No projects yet").foregroundStyle(Theme.secondaryText)
            }
            // pinned projects on top (in the order they were pinned), a thin line, then the others
            let pinned = model.s.pinnedProjects
            ForEach(pinned, id: \.id) { p in projectBlock(p) }
            if !pinned.isEmpty && !model.s.unpinnedProjects.isEmpty {
                Rectangle().fill(Theme.border).frame(height: 1)
                    .padding(.horizontal, 8)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            ForEach(model.s.unpinnedProjects, id: \.id) { p in projectBlock(p) }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(Theme.sidebar)   // a solid gray, all the way to the top, as the Claude app's sidebar
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .dropDestination(for: URL.self) { urls, _ in
            let folders = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            for f in folders { model.addProject(f.path) }
            return !folders.isEmpty
        }
        .confirmationDialog(confirmTitle, isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                            titleVisibility: .visible) {
            Button(confirmButton, role: .destructive) {
                switch confirm {
                case .project(let id, _): model.deleteProject(id)
                case .thread(let id, _): model.deleteThread(id)
                case nil: break
                }
                confirm = nil
            }
            Button("Cancel", role: .cancel) { confirm = nil }
        } message: {
            Text(confirmMessage)
        }
        .alert("Rename Thread", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Title", text: $newTitle)
            Button("Rename") {
                if let t = renaming { model.renameThread(t.id, newTitle) }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }

    private var confirmTitle: String {
        switch confirm {
        case .project(_, let name): return "Remove the project “\(name)”?"
        case .thread(_, let title): return "Delete the thread “\(title)”?"
        case nil: return ""
        }
    }
    private var confirmButton: String {
        if case .project = confirm { return "Remove Project" }
        return "Delete Thread"
    }
    private var confirmMessage: String {
        if case .project = confirm { return "Its threads are deleted from Charness. The folder on disk is not touched." }
        return "Its messages are deleted from Charness. Files Claude changed stay as they are."
    }

    /// A project and its threads, as one block; the one holding the open thread is a gray card.
    @ViewBuilder private func projectBlock(_ p: Project) -> some View {
        // a project and its threads are one block; the one holding the open thread is a gray card
        let threads = model.s.threads(of: p.id)
        let open = !model.collapsed.contains(p.id)
        // the gray card: the open thread is in this project's list (a settled one is under "Settled" instead)
        let current = threads.contains { $0.id == model.selection }
        VStack(alignment: .leading, spacing: 4) {
            ProjectHeader(project: p, open: open, branch: model.branches[p.id], pinned: p.pinnedAt != nil,
                          toggle: {
                              // folding and unfolding happen at once, no animation
                              var t = Transaction()
                              t.disablesAnimations = true
                              withTransaction(t) {
                                  if open { model.collapsed.insert(p.id) } else { model.collapsed.remove(p.id) }
                              }
                          },
                          onNewThread: { model.newThread(p.id) },
                          onTogglePin: { model.setPinned(p.id, p.pinnedAt == nil) })
                .contextMenu {
                    Button("New Thread") { model.newThread(p.id) }
                    Button(p.pinnedAt == nil ? "Pin Project" : "Unpin Project") { model.setPinned(p.id, p.pinnedAt == nil) }
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p.path)])
                    }
                    Divider()
                    Button("Remove Project…", role: .destructive) { confirm = .project(id: p.id, name: p.name) }
                }
            if open {
                if threads.isEmpty {
                    Text("No threads yet")
                        .font(Theme.font(12))
                        .foregroundStyle(Theme.secondaryText)
                        .padding(.leading, 25)
                        .padding(.vertical, 4)
                }
                ForEach(threads, id: \.id) { t in
                    ThreadRow(model: model, thread: t, active: model.selection == t.id,
                              onClose: { model.setArchived(t.id, true) })
                        .onTapGesture { if t.id != model.s.current?.thread.id { model.openThread(t.id) } }
                        .contextMenu {
                            Button("Rename…") { newTitle = t.title; renaming = t }
                            Button("Settle") { model.setArchived(t.id, true) }
                            Divider()
                            Button("Delete Thread…", role: .destructive) { confirm = .thread(id: t.id, title: t.title) }
                        }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background {
            if current { RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.projectActive) }
        }
        .listRowInsets(EdgeInsets(top: 3, leading: 0, bottom: 3, trailing: 0))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private var footer: some View {
        let s = model.s
        let settled = s.settledThreads
        return VStack(spacing: 0) {
            Rectangle().fill(Theme.border).frame(height: 1)   // a line in the theme's border color
            // "Settled  3" above the user, as in T3 Code: folded by default; opened, every project's settled
            // threads (newest first), each to open, restore or delete
            if !settled.isEmpty {
                SettledHeader(count: settled.count, open: model.settledOpen) {
                    var t = Transaction()
                    t.disablesAnimations = true
                    withTransaction(t) { model.settledOpen.toggle() }
                }
                if model.settledOpen {
                    ViewThatFits(in: .vertical) {
                        settledList(settled)
                        ScrollView { settledList(settled) }
                    }
                    .frame(maxHeight: 240)
                }
                Rectangle().fill(Theme.border).frame(height: 1)   // a line in the theme's border color
            }
            HStack(spacing: 10) {
                UserBadge()
                Spacer()
                Button { model.toggleDrawer(.network) } label: {
                    Image(systemName: !s.guardOn ? "shield.slash" : s.blockedCount > 0 ? "exclamationmark.shield" : "checkmark.shield")
                        .foregroundStyle(!s.guardOn ? Color.secondary : s.blockedCount > 0 ? Color.orange : Color.green)
                }
                .buttonStyle(.borderless)
                .help(s.guardOn ? "Egress guard on · \(s.allow.count) allowed · \(s.blockedCount) blocked" : "Egress guard OFF")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
        .background(Theme.sidebar)
    }

    private func settledList(_ settled: [ChatThread]) -> some View {
        VStack(spacing: 2) {
            ForEach(settled, id: \.id) { t in
                ThreadRow(model: model, thread: t, active: model.selection == t.id, archived: true,
                          badge: model.s.projects.first { $0.id == t.projectId }?.name,
                          onRestore: { model.setArchived(t.id, false) },
                          onClose: { confirm = .thread(id: t.id, title: t.title) })
                    .onTapGesture { if t.id != model.s.current?.thread.id { model.openThread(t.id) } }
                    .contextMenu {
                        Button("Restore") { model.setArchived(t.id, false) }
                        Divider()
                        Button("Delete Permanently…", role: .destructive) { confirm = .thread(id: t.id, title: t.title) }
                    }
            }
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 6)
    }
}

/// A project's line: its badge and name (a click folds or unfolds its threads), and on the right, on hover, the
/// new-thread button and the chevron.
struct ProjectHeader: View {
    let project: Project
    let open: Bool
    /// The folder's git branch, shown under its name while the project is open.
    let branch: String?
    /// Pinned to the top of the sidebar: a pin after its name (a click unpins it).
    let pinned: Bool
    let toggle: () -> Void
    let onNewThread: () -> Void
    let onTogglePin: () -> Void
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerLine
            branchLine
        }
    }

    private var headerLine: some View {
        HStack(spacing: 7) {
            ProjectBadge(name: project.name)
            Text(project.name)
                .font(Theme.font(Theme.sidebarSize))
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(project.path)
            if pinned {
                Button(action: onTogglePin) {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9, weight: .medium))
                        .rotationEffect(.degrees(45))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.secondaryText)
                .help("Pinned: click to unpin")
            }
            Spacer(minLength: 4)
            // on the right, on hover: pin / unpin, new thread, then (at the very end) the chevron; the same size
            Button(action: onTogglePin) {
                Image(systemName: pinned ? "pin.slash" : "pin")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.secondaryText)
            .help(pinned ? "Unpin project" : "Pin project to the top")
            .opacity(hovering ? 1 : 0)
            Button(action: onNewThread) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.secondaryText)
            .help("New thread")
            .opacity(hovering ? 1 : 0)
            Image(systemName: "chevron.down")
                .font(.system(size: 11, weight: .semibold))
                .rotationEffect(.degrees(open ? 0 : -90))
                .frame(width: 16, height: 16)
                .foregroundStyle(Theme.secondaryText)
                .opacity(hovering || !open ? 1 : 0)
        }
        .padding(.vertical, 3)
        // the hover background reaches a little past the line's ends, without moving anything
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? Theme.projectHover : Color.clear))
        .padding(.horizontal, -6)
        .contentShape(Rectangle())
        .onTapGesture(perform: toggle)
        .onHover { hovering = $0 }
    }

    /// The git branch, under the name (lined up with it, past the badge), while the project is open.
    @ViewBuilder private var branchLine: some View {
        if open, let branch {
            HStack(spacing: 4) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: Theme.sidebarSize - 3, weight: .medium))
                Text(branch)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .font(Theme.font(Theme.sidebarSize - 2))
            .foregroundStyle(Theme.secondaryText)
            .padding(.leading, 25)
            .padding(.bottom, 3)
            .help("Git branch")
        }
    }
}

/// You, at the foot of the sidebar: your initial in a gray circle and your first name, from your Mac account
/// (System Settings ▸ Users & Groups).
struct UserBadge: View {
    private static let name: String = {
        let full = NSFullUserName().trimmingCharacters(in: .whitespaces)
        return full.isEmpty ? NSUserName() : full
    }()

    var body: some View {
        let first = Self.name.split(separator: " ").first.map(String.init) ?? Self.name
        HStack(spacing: 8) {
            Text(String(first.prefix(1)).uppercased())
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.text)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Theme.selection))
            Text(first)
                .font(Theme.font(Theme.sidebarSize))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
        }
        .help(Self.name)
    }
}

/// A project's two letters on a soft color, as the Claude app marks folders.
struct ProjectBadge: View {
    let name: String

    var body: some View {
        let colors = Theme.badges[ClientText.projectColorIndex(name, count: Theme.badges.count)]
        Text(ClientText.projectInitials(name))
            .font(.system(size: 8.5, weight: .bold))
            .foregroundStyle(colors.1)
            .frame(width: 18, height: 18)
            .background(RoundedRectangle(cornerRadius: 4.5, style: .continuous).fill(colors.0))
    }
}

/// One thread under its project, its name lined up with the project's name and branch: the open thread black on
/// a gray background (Theme.threadActive), the others gray with none.
struct ThreadRow: View {
    @ObservedObject var model: AppModel
    let thread: ChatThread
    let active: Bool
    /// In the "Settled" section: its buttons are restore and delete (asking first) instead of ×.
    var archived = false
    /// The project's name, shown as its badge before the title (in "Settled", where threads of every project mix).
    var badge: String? = nil
    var onRestore: (() -> Void)? = nil
    /// The × on hover: settles the thread; for a settled one, the trash: asks to delete it for good.
    let onClose: () -> Void
    @State private var hovering = false

    var body: some View {
        let needs = model.s.needsApproval(thread.id)
        let busy = model.s.busy.contains(thread.id)
        HStack(spacing: 6) {
            if let badge { ProjectBadge(name: badge).help(badge) }
            Text(thread.title)
                .font(Theme.font(Theme.sidebarSize))
                .foregroundStyle(active ? Theme.text : Theme.secondaryText)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            if needs {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange).help("Waiting for your approval")
            } else if busy {
                ProgressView().controlSize(.mini).help("Running")
            }
            if hovering {
                if let onRestore { rowButton("arrow.uturn.backward", "Restore thread", onRestore) }
                rowButton(archived ? "trash" : "xmark", archived ? "Delete permanently…" : "Settle thread", onClose)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background {
            if active { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.threadActive) }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        // under a project, the name starts 25 points in, as the project's name (past its 18-point badge and 7 of
        // space): 17 + 8 padding; in "Settled" the row has its own badge
        .padding(.leading, badge == nil ? 17 : 0)
    }

    private func rowButton(_ icon: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 16, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.secondaryText)
        .help(help)
    }
}

/// "Settled  3" above the user at the bottom of the sidebar, as T3 Code's shelf: opens and closes the list of
/// settled threads.
struct SettledHeader: View {
    let count: Int
    let open: Bool
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text("Settled")
                .font(Theme.font(12, weight: .semibold))
                .foregroundStyle(Theme.text)
            Text("\(count)")
                .font(Theme.font(12))
                .monospacedDigit()
                .foregroundStyle(Theme.secondaryText)
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .rotationEffect(.degrees(open ? 90 : 0))
                .foregroundStyle(Theme.secondaryText)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture(perform: toggle)
        .help(open ? "Hide settled threads" : "Show settled threads")
    }
}

// MARK: - detail: conversation, message box, toolbar, inspector

struct DetailView: View {
    @ObservedObject var model: AppModel
    /// Files are being dragged over the conversation.
    @State private var dropping = false
    /// The thread's name is being edited in the header (after a double-click on it).
    @State private var editingTitle = false
    @State private var titleDraft = ""
    @FocusState private var titleFocused: Bool
    /// Light or dark, as the window shows it now (for the toolbar's sun / moon).
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let t = model.s.current?.thread
        VStack(spacing: 0) {
            // the line under the header, drawn here so it starts exactly at the chat's edge (macOS's own header
            // background started a few points left of the divider, in a slightly different gray)
            if model.everConnected && !model.s.connected {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reconnecting to the Charness server…")
                }
                .font(.callout)
                .frame(maxWidth: .infinity)
                .padding(6)
                .background(Color.orange.opacity(0.15))
            }
            ConversationView(model: model)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if t != nil || model.loadingThread {
                ComposerView(model: model)
            }
        }
        // The header is drawn here, not by macOS: the window's own header background (and the line under it) started
        // a couple of points left of the divider. The chat's background goes up under the title, so the header starts
        // exactly where the chat does; Theme.header is its color, Theme.border the line under it.
        .background { Theme.chat }   // the chat itself: white, below the header only
        .background(Theme.header.ignoresSafeArea(edges: .top))
        .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
        .toolbarBackground(.hidden, for: .windowToolbar)
        // files dropped anywhere on the conversation are attached to the message
        .dropDestination(for: URL.self) { urls, _ in
            model.dropFiles(urls)
        } isTargeted: { dropping = $0 && model.s.current != nil }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Theme.secondaryText, style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.chat.opacity(0.85)))
                    .overlay {
                        Label("Drop files to attach", systemImage: "paperclip")
                            .font(Theme.font(15, weight: .medium))
                            .foregroundStyle(Theme.secondaryText)
                    }
                    .padding(12)
                    .allowsHitTesting(false)
            }
        }
        // no title text: the header draws "project / thread" itself (headerCrumb). The title stays "visible" (not
        // window.titleVisibility = .hidden), as hiding it moves the Changes / Network buttons to the left edge.
        .navigationTitle("")
        .onChange(of: t?.id) { _, _ in editingTitle = false }
        .toolbar {
            // "project / thread" at the leading edge. In the toolbar, not drawn under it, so a double-click on the
            // name reaches it (under the title bar, a double-click zooms the window).
            ToolbarItem(placement: .navigation) {
                headerCrumb
                    .padding(.leading, 6)
            }
            // the thread's model and mode are next to the message box (ComposerView)
            // light / dark: the icon is the mode a click switches to; right-click to follow macOS again
            ToolbarItem(placement: .primaryAction) {
                Button { model.toggleAppearance() } label: {
                    Label(colorScheme == .dark ? "Light Mode" : "Dark Mode",
                          systemImage: colorScheme == .dark ? "sun.max" : "moon")
                }
                .help(colorScheme == .dark ? "Switch to light mode" : "Switch to dark mode")
                .contextMenu {
                    Button("Light") { model.setAppearance(false) }
                    Button("Dark") { model.setAppearance(true) }
                    Divider()
                    Button("Match System Appearance") { model.setAppearance(nil) }
                        .disabled(model.darkMode == nil)
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button { model.toggleDrawer(.changes) } label: { Label("Changes", systemImage: "plusminus") }
                    .help("Changes in the project (git)")
            }
            ToolbarItem(placement: .primaryAction) {
                Button { model.toggleDrawer(.network) } label: { Label("Network", systemImage: "network") }
                    .help("Network log and allow-list")
            }
        }
        .inspector(isPresented: Binding(get: { model.drawer != nil }, set: { show in
            if !show { model.drawer = nil } else if model.drawer == nil { model.toggleDrawer(.changes) }
        })) {
            DrawerView(model: model)
                .inspectorColumnWidth(min: 300, ideal: 400, max: 700)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard t != nil, !model.isBusy else { return false }
            let files = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true }
            if files.isEmpty { return false }
            model.attach(files)
            return true
        }
    }

    private var headerCrumb: some View {
        let t = model.s.current?.thread
        let project = t.flatMap { th in model.s.projects.first(where: { $0.id == th.projectId }) }
        return HStack(spacing: 10) {
            if let project {
                ProjectBadge(name: project.name)
                Text(project.name)
                    .foregroundStyle(Theme.secondaryText)
                Text("/")
                    .foregroundStyle(Theme.secondaryText)
            }
            if editingTitle, t != nil {
                TextField("Thread name", text: $titleDraft)
                    .textFieldStyle(.plain)
                    .foregroundStyle(Theme.text)
                    .frame(width: 360)
                    .focused($titleFocused)
                    .onSubmit { commitTitle() }
                    .onKeyPress(.escape) { cancelTitle(); return .handled }
                    .onExitCommand { cancelTitle() }
                    .onChange(of: titleDraft) { _, typed in
                        let kept = ClientText.typedTitle(typed)
                        if kept != typed { titleDraft = kept }
                    }
                    .onChange(of: titleFocused) { _, focused in if !focused { commitTitle() } }
            } else {
                Text(ClientText.clipped(t?.title ?? "Charness", limit: ClientText.titleLimit))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .frame(maxWidth: 520, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { startEditingTitle() }
                    .help(t == nil ? "" : "Double-click to rename")
            }
            if model.s.mock {
                Text("MOCK").font(.caption).foregroundStyle(Theme.secondaryText)
            }
        }
        .font(Theme.font(13.5))
    }

    /// Double-click on the name: an edit box with the name in it, selected, ready to type over.
    private func startEditingTitle() {
        guard let t = model.s.current?.thread else { return }
        titleDraft = ClientText.typedTitle(t.title)
        editingTitle = true
        DispatchQueue.main.async { titleFocused = true }
    }

    /// ↩ or clicking away saves the name, tidied (ClientText.threadTitle); with nothing left, or nothing changed,
    /// the old name stays.
    private func commitTitle() {
        guard editingTitle else { return }
        editingTitle = false
        guard let t = model.s.current?.thread, let title = ClientText.threadTitle(titleDraft),
              title != ClientText.threadTitle(t.title) else { return }
        model.renameThread(t.id, title)
    }

    /// esc leaves the name as it was.
    private func cancelTitle() {
        editingTitle = false
        titleFocused = false
    }
}

/// The message box, laid out like the Claude app's: a rounded field with the send key inside it, and under it a
/// "+" menu on the left and the thread's model and permission mode on the right, each a quiet button that opens a
/// small menu.
struct ComposerView: View {
    @ObservedObject var model: AppModel
    @State private var height: CGFloat = 34

    var body: some View {
        let t = model.s.current?.thread
        let busy = model.isBusy
        VStack(alignment: .leading, spacing: 8) {
            if !model.attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(model.attachments) { a in
                            FileChip(name: a.name, size: a.size) { model.removeAttachment(a) }
                        }
                    }
                    .padding(.horizontal, 2)
                }
            }
            HStack(alignment: .bottom, spacing: 6) {
                ZStack(alignment: .topLeading) {
                    ComposerTextView(text: $model.draft, height: $height, enabled: t != nil,
                                     focusRequest: model.focusRequest, onSend: { model.sendOrStop() },
                                     onPasteFiles: { model.dropFiles($0) }, onPasteImage: { model.pasteImage($0) })
                    if model.draft.isEmpty {
                        Text(t == nil ? "Loading…" : "Ask Charness")
                            .font(Theme.font(Theme.userSize))
                            .foregroundStyle(Theme.secondaryText)
                            .padding(.leading, 9)
                            .padding(.top, 8)
                            .allowsHitTesting(false)
                    }
                }
                .frame(height: height)
                sendKey(busy: busy)
            }
            .padding(.leading, 8)
            .padding(.trailing, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.chat))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.border))
            .shadow(color: .black.opacity(0.05), radius: 8, y: 2)

            if let t { bar(t, busy: busy) }
        }
        .frame(maxWidth: Theme.columnWidth)
        .padding(.horizontal, 32)
        .padding(.top, 6)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity)
        // ⌘U attaches files, as in the Claude app
        .background(Button("") { attach() }.keyboardShortcut("u", modifiers: .command).opacity(0))
    }

    /// Send (a return arrow) or, while Claude works, Stop.
    @ViewBuilder private func sendKey(busy: Bool) -> some View {
        Group {
            if busy {
                Button { model.sendOrStop() } label: {
                    // just a small dark square, as in the Claude app
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(Theme.text)
                        .frame(width: 11, height: 11)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Stop")
            } else if model.uploading != nil {
                ProgressView().controlSize(.small).frame(width: 22, height: 22)
            } else {
                Button { model.sendOrStop() } label: {
                    Image(systemName: "return")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(model.canSend ? Theme.text : Theme.secondaryText.opacity(0.7))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Send (Return) · new line: Shift-Return")
                .disabled(!model.canSend)
            }
        }
        .padding(.bottom, min(max((height - 22) / 2, 0), 6))   // centred on one line, at the bottom of several
    }

    /// Under the box: "+" on the left, what's going on in the middle, model and mode on the right.
    private func bar(_ t: ChatThread, busy: Bool) -> some View {
        let modelName = model.s.models.first(where: { $0.id == t.model })?.label ?? (t.model.isEmpty ? "Default" : t.model)
        // "Sonnet 5.5 · High" once an effort is picked; just the model with its default effort
        let modelLabel = t.effort.isEmpty ? modelName : modelName + " · " + ClientText.effortLabel(t.effort)
        let modeTint: Color = t.mode == "full" ? .red : t.mode == "commands" ? .orange : Theme.text
        return HStack(spacing: 4) {
            BarButton(help: "Attach files", menu: {
                var items: [NativeMenu.Entry] = [
                    .item(title: "Attach files…", icon: "paperclip", key: "u", enabled: !busy && model.uploading == nil, action: { attach() }),
                ]
                items.append(.item(title: "Compact conversation",
                                   subtitle: ClientText.wrap("Replace the history with a summary, so each message sends less", width: 44),
                                   icon: "rectangle.compress.vertical", enabled: model.canCompact, action: { model.compact() }))
                items.append(.separator)
                if let path = projectPath(t), !path.isEmpty {
                    items.append(.item(title: "Show project in Finder", icon: "folder", action: {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                    }))
                }
                return items
            }) {
                Image(systemName: "plus").font(.system(size: 14, weight: .regular)).frame(width: 12)
            }

            Spacer(minLength: 8)
            if let up = model.uploading {
                Text(up).lineLimit(1).foregroundStyle(Theme.secondaryText)
            }
            Spacer(minLength: 8)

            BarButton(help: "Model and effort for this thread", menu: {
                var items = model.s.models.map { o -> NativeMenu.Entry in
                    .item(title: o.label, subtitle: ClientText.wrap(ClientText.modelBlurb(o.id), width: 44), checked: o.id == t.model,
                          action: { model.patchThread(["model": .string(o.id)]) })
                }
                // how hard it thinks (Claude Code's --effort), as a row like the Claude app's: only the levels this
                // model takes, the picked one (or the model's default) in a pill. Picking the default saves nothing.
                let levels = ClientText.effortLevels(for: t.model)
                if !levels.isEmpty {
                    let fallback = ClientText.defaultEffort(for: t.model)
                    items.append(.separator)
                    items.append(.header("Effort"))
                    items.append(.segments(options: levels.map { (id: $0, label: ClientText.effortLabel($0)) },
                                           selected: t.effort.isEmpty ? fallback : t.effort,
                                           action: { level in
                                               model.patchThread(["effort": .string(level == fallback ? "" : level)])
                                           }))
                }
                return items
            }) {
                Text(modelLabel)
            }

            BarButton(help: ClientText.modeHint(t.mode), menu: {
                [NativeMenu.Entry.header("Permission mode")] + model.s.modes.map { o -> NativeMenu.Entry in
                    .item(title: o.label, subtitle: ClientText.wrap(ClientText.modeHint(o.id), width: 44),
                          checked: o.id == t.mode, warn: o.id == "full",
                          action: { model.patchThread(["mode": .string(o.id)]) })
                }
            }) {
                HStack(spacing: 4) {
                    if t.mode == "full" { Image(systemName: "exclamationmark.triangle.fill") }
                    Text(ClientText.modeShort(t.mode))
                }
                .foregroundStyle(modeTint)
            }
        }
        .font(Theme.font(Theme.uiSize))
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 2)
    }

    private func attach() {
        guard model.s.current != nil, !model.isBusy, model.uploading == nil else { return }
        model.pickFiles()
    }

    private func projectPath(_ t: ChatThread) -> String? {
        model.s.projects.first(where: { $0.id == t.projectId })?.path
    }
}

/// A quiet button in the bar under the message box: plain text, a gray pill on hover. Clicking it opens a native
/// menu just above it.
struct BarButton<Content: View>: View {
    let help: String
    let menu: () -> [NativeMenu.Entry]
    @ViewBuilder let content: () -> Content
    @State private var hover = false
    @State private var anchor = MenuAnchor.Box()

    var body: some View {
        Button { NativeMenu.show(menu(), above: anchor.view) } label: {
            content()
                .padding(.horizontal, 7)
                .frame(minHeight: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hover ? Theme.selection : Color.clear))
                .background(MenuAnchor(box: anchor))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hover = $0 }
        .help(help)
    }
}

/// An empty AppKit view behind a button, so a native menu can be placed against it.
struct MenuAnchor: NSViewRepresentable {
    final class Box { weak var view: NSView? }
    let box: Box
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        box.view = v
        return v
    }
    func updateNSView(_ v: NSView, context: Context) { box.view = v }
}

/// A native macOS menu, as the Claude app's are, opened just above a button.
@MainActor
enum NativeMenu {
    enum Entry {
        case header(String)
        case separator
        case item(title: String, subtitle: String = "", icon: String? = nil, checked: Bool = false, key: String = "",
                  enabled: Bool = true, warn: Bool = false, action: () -> Void)
        /// A row of choices side by side, the picked one in a pill (the model menu's efforts).
        case segments(options: [(id: String, label: String)], selected: String, action: (String) -> Void)
    }

    private final class Target: NSObject {
        let actions: [() -> Void]
        init(_ actions: [() -> Void]) { self.actions = actions }
        @objc func run(_ sender: NSMenuItem) {
            if actions.indices.contains(sender.tag) { actions[sender.tag]() }
        }
    }
    /// Menu items hold their target weakly; this keeps the last menu's alive.
    private static var target: Target?

    static func show(_ entries: [Entry], above view: NSView?) {
        guard let view else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        // the picked item's ✓ goes at the right edge, as in the Claude app (macOS's own check is always on the left)
        menu.showsStateColumn = false
        let checkAt = checkColumn(entries)
        var actions: [() -> Void] = []
        for e in entries {
            switch e {
            case .header(let title):
                menu.addItem(.sectionHeader(title: title))
            case .separator:
                menu.addItem(.separator())
            case .item(let title, let subtitle, let icon, let checked, let key, let enabled, let warn, let action):
                let item = NSMenuItem(title: title, action: #selector(Target.run(_:)), keyEquivalent: key)
                if !key.isEmpty { item.keyEquivalentModifierMask = .command }
                item.tag = actions.count
                actions.append(action)
                item.isEnabled = enabled
                if let icon { item.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil) }
                style(item, title: title, subtitle: subtitle, warn: warn, checkAt: checked ? checkAt : nil)
                if checked { item.setAccessibilityValue("selected") }
                menu.addItem(item)
            case .segments(let options, let selected, let action):
                let item = NSMenuItem()
                item.view = MenuSegmentsView(options: options, selected: selected, action: action)
                menu.addItem(item)
            }
        }
        let t = Target(actions)
        target = t
        for item in menu.items where item.action != nil { item.target = t }
        // The menu opens at a point on the screen, not "in" the button's view: given a view, AppKit asks it for the
        // menu's accessibility parent, and SwiftUI answers by building the accessibility tree of the whole window
        // (every text in the conversation), which made each menu's first opening take seconds.
        guard let window = view.window else { return }
        let top = view.convert(NSPoint(x: 0, y: view.isFlipped ? 0 : view.bounds.height), to: nil)
        let screenTop = window.convertPoint(toScreen: top)
        // the menu's top-left corner goes here: just above the button, so the menu sits over it
        let gap: CGFloat = 6
        menu.popUp(positioning: nil, at: NSPoint(x: screenTop.x - 4, y: screenTop.y + menu.size.height + gap), in: nil)
    }

    private static let titleFont = NSFont.menuFont(ofSize: 0)
    private static let subtitleFont = NSFont.menuFont(ofSize: NSFont.smallSystemFontSize)

    /// Where the ✓ ends: past the widest title or description line in the menu (and as far right as the effort
    /// row reaches), so it lines up at the menu's right edge.
    private static func checkColumn(_ entries: [Entry]) -> CGFloat {
        var widest: CGFloat = 0
        var rowWidth: CGFloat = 0
        for e in entries {
            switch e {
            case .item(let title, let subtitle, let icon, _, _, _, _, _):
                let iconRoom: CGFloat = icon == nil ? 0 : 22
                widest = max(widest, iconRoom + (title as NSString).size(withAttributes: [.font: titleFont]).width)
                for line in subtitle.split(separator: "\n") {
                    widest = max(widest, iconRoom + (String(line) as NSString).size(withAttributes: [.font: subtitleFont]).width)
                }
            case .segments(let options, let selected, let action):
                rowWidth = MenuSegmentsView(options: options, selected: selected, action: action).frame.width - 28
            default:
                break
            }
        }
        return ceil(max(widest + 28, rowWidth))
    }

    /// A description under the title (macOS 14.4 has a place for it; before that it's a second, smaller line),
    /// red for a risky choice, and a ✓ at `checkAt` (a right-aligned tab stop) for the picked one. The text color is
    /// only set for red, so a highlighted item still turns white.
    private static func style(_ item: NSMenuItem, title: String, subtitle: String, warn: Bool, checkAt: CGFloat?) {
        var attrs: [NSAttributedString.Key: Any] = [.font: titleFont]
        if warn { attrs[.foregroundColor] = NSColor.systemRed }
        let s = NSMutableAttributedString(string: title, attributes: attrs)
        if let checkAt {
            s.append(NSAttributedString(string: "\t✓", attributes: attrs))
            let para = NSMutableParagraphStyle()
            para.tabStops = [NSTextTab(textAlignment: .right, location: checkAt)]
            s.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: s.length))
        }
        if #available(macOS 14.4, *) {
            if !subtitle.isEmpty { item.subtitle = subtitle }
            if warn || checkAt != nil { item.attributedTitle = s }
            return
        }
        guard !subtitle.isEmpty || warn || checkAt != nil else { return }
        if !subtitle.isEmpty {
            s.append(NSAttributedString(string: "\n" + subtitle, attributes: [
                .font: subtitleFont,
                .foregroundColor: NSColor.secondaryLabelColor,
            ]))
        }
        item.attributedTitle = s
    }
}

/// A menu row of choices side by side, as the effort row in the Claude app's model picker: each choice's name, the
/// picked one in a gray pill, a lighter one under the mouse; a click picks one and closes the menu. Drawn in
/// AppKit (a SwiftUI view inside a menu item doesn't take clicks reliably), with system colors, so it follows
/// light and dark.
final class MenuSegmentsView: NSView {
    private let options: [(id: String, label: String)]
    private let selected: String
    private let action: (String) -> Void
    private var hovered: Int?
    private var rects: [NSRect] = []

    private static let font = NSFont.menuFont(ofSize: 0)
    private static let inset: CGFloat = 14, padX: CGFloat = 8, gap: CGFloat = 2, height: CGFloat = 30, pill: CGFloat = 24

    init(options: [(id: String, label: String)], selected: String, action: @escaping (String) -> Void) {
        self.options = options
        self.selected = selected
        self.action = action
        var x = Self.inset - Self.padX
        for o in options {
            let w = ceil((o.label as NSString).size(withAttributes: [.font: Self.font]).width) + Self.padX * 2
            rects.append(NSRect(x: x, y: (Self.height - Self.pill) / 2, width: w, height: Self.pill))
            x += w + Self.gap
        }
        super.init(frame: NSRect(x: 0, y: 0, width: x + Self.inset, height: Self.height))
        autoresizingMask = [.width]
        setAccessibilityRole(.radioGroup)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways],
                                       owner: self, userInfo: nil))
    }

    private func index(at event: NSEvent) -> Int? {
        let p = convert(event.locationInWindow, from: nil)
        return rects.firstIndex { $0.insetBy(dx: -Self.gap / 2, dy: -3).contains(p) }
    }

    override func mouseMoved(with event: NSEvent) { setHovered(index(at: event)) }
    override func mouseExited(with event: NSEvent) { setHovered(nil) }

    private func setHovered(_ i: Int?) {
        guard i != hovered else { return }
        hovered = i
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let i = index(at: event) else { return }
        let id = options[i].id
        enclosingMenuItem?.menu?.cancelTracking()
        // after the menu closes, as a menu item's action runs
        DispatchQueue.main.async { [action] in action(id) }
    }

    override func draw(_ dirtyRect: NSRect) {
        for (i, o) in options.enumerated() {
            let r = rects[i]
            let picked = o.id == selected
            if picked || i == hovered {
                (picked ? NSColor.quaternaryLabelColor : NSColor.quaternaryLabelColor.withAlphaComponent(0.5)).setFill()
                NSBezierPath(roundedRect: r, xRadius: 7, yRadius: 7).fill()
            }
            let attrs: [NSAttributedString.Key: Any] = [.font: Self.font,
                                                        .foregroundColor: picked ? NSColor.labelColor : NSColor.secondaryLabelColor]
            let size = (o.label as NSString).size(withAttributes: attrs)
            (o.label as NSString).draw(at: NSPoint(x: r.midX - size.width / 2, y: r.midY - size.height / 2), withAttributes: attrs)
        }
    }
}

/// The message box: an NSTextView, which tells Return (send) from Shift-Return (new line) reliably and handles
/// input methods. Grows with its text up to 220 points.
struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    var enabled: Bool
    var focusRequest: Int
    var onSend: () -> Void
    /// Files or a picture pasted (⌘V) instead of text: true when they were taken as attachments.
    var onPasteFiles: ([URL]) -> Bool = { _ in false }
    var onPasteImage: (Data) -> Bool = { _ in false }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        // a text view in a scroll view, as NSTextView.scrollableTextView() makes one, but of our own class (for paste)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 32))
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        let size = scroll.contentSize
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(containerSize: NSSize(width: size.width, height: .greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        let tv = PasteTextView(frame: NSRect(origin: .zero, size: size), textContainer: container)
        tv.minSize = NSSize(width: 0, height: size.height)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        scroll.documentView = tv
        let c = context.coordinator
        tv.onPasteFiles = { [weak c] urls in c?.parent.onPasteFiles(urls) ?? false }
        tv.onPasteImage = { [weak c] png in c?.parent.onPasteImage(png) ?? false }
        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.font = Theme.nsFont(Theme.userSize)
        tv.textColor = Theme.nsText
        tv.insertionPointColor = Theme.nsText
        tv.textContainerInset = NSSize(width: 4, height: 7)
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.string = text
        // drops go to the conversation (dropped files become attachments), not into the text as file paths
        tv.unregisterDraggedTypes()
        context.coordinator.textView = tv
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        c.parent = self
        guard let tv = scroll.documentView as? NSTextView else { return }
        tv.unregisterDraggedTypes()   // AppKit registers them again when the text view changes (e.g. editable)
        if tv.string != text { tv.string = text }
        tv.isEditable = enabled
        tv.isSelectable = enabled
        if focusRequest != c.lastFocus {
            c.lastFocus = focusRequest
            DispatchQueue.main.async { if enabled { tv.window?.makeFirstResponder(tv) } }
        }
        DispatchQueue.main.async { c.recalc() }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView
        weak var textView: NSTextView?
        var lastFocus = 0

        init(_ parent: ComposerTextView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let tv = textView else { return }
            parent.text = tv.string
            recalc()
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            let flags = NSApp.currentEvent?.modifierFlags ?? []
            if flags.contains(.shift) || flags.contains(.option) {
                textView.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            parent.onSend()
            return true
        }

        func recalc() {
            guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
            lm.ensureLayout(for: tc)
            let h = ceil(lm.usedRect(for: tc).height + tv.textContainerInset.height * 2)
            let clamped = min(max(h, 32), 220)
            if abs(parent.height - clamped) > 0.5 { parent.height = clamped }
        }
    }
}

/// The message box's text view: ⌘V (or Paste in its menu) with files copied in Finder attaches them, and with a
/// picture (a screenshot, an image copied from a page) attaches it as a PNG. Text pastes as usual; when the
/// clipboard has both text and a picture (as Word or Pages put there), it's text.
final class PasteTextView: NSTextView {
    var onPasteFiles: (([URL]) -> Bool)?
    var onPasteImage: ((Data) -> Bool)?

    override func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        if let urls = Self.fileURLs(pb), !urls.isEmpty, onPasteFiles?(urls) == true { return }
        if pb.string(forType: .string) == nil, let png = Self.png(pb), onPasteImage?(png) == true { return }
        super.paste(sender)
    }

    /// Paste stays on for a clipboard with only a picture or files (a plain-text view would turn it off).
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)) && isEditable {
            let pb = NSPasteboard.general
            if Self.fileURLs(pb)?.isEmpty == false || pb.canReadObject(forClasses: [NSImage.self], options: nil) { return true }
        }
        return super.validateUserInterfaceItem(item)
    }

    static func fileURLs(_ pb: NSPasteboard) -> [URL]? {
        pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
    }

    /// The clipboard's picture as PNG: as it is if it's a PNG already, converted from TIFF or any other image.
    static func png(_ pb: NSPasteboard) -> Data? {
        if let data = pb.data(forType: .png) { return data }
        let tiff = pb.data(forType: .tiff) ?? NSImage(pasteboard: pb)?.tiffRepresentation
        guard let tiff, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}

// MARK: - inspector: Changes and Network

struct DrawerView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            Picker("Panel", selection: Binding(get: { model.drawer ?? .changes }, set: { tab in
                model.drawer = tab
                if tab == .changes { model.loadDiff() }
            })) {
                Text("Changes").tag(DrawerTab.changes)
                Text("Network").tag(DrawerTab.network)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(10)
            Rectangle().fill(Theme.border).frame(height: 1)   // a line in the theme's border color
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if model.drawer == .network { NetworkPanel(model: model) } else { ChangesPanel(model: model) }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onChange(of: model.s.current?.thread.id ?? "") { _, _ in if model.drawer == .changes { model.loadDiff() } }
    }
}

struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 6)
    }
}

struct ChangesPanel: View {
    @ObservedObject var model: AppModel

    var body: some View {
        if model.s.current == nil {
            Text("Open a thread to see its project changes.").foregroundStyle(.secondary)
        } else {
            HStack {
                SectionLabel(text: "Status")
                Spacer()
                Button { model.loadDiff() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .labelStyle(.iconOnly)
                    .help("Refresh")
            }
            switch model.diff {
            case .idle, .loading:
                ProgressView().controlSize(.small)
            case .failed(let msg):
                Text(msg).foregroundStyle(.secondary)
            case .notRepo:
                Text("This project is not a git repository, so there is nothing to diff.").foregroundStyle(.secondary)
            case .loaded(let status, let diff, let truncated):
                PreText(text: status.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "(clean)" : status.trimmingCharacters(in: .newlines))
                SectionLabel(text: "Diff vs HEAD")
                if diff.isEmpty {
                    Text("No tracked-file changes.").foregroundStyle(.secondary)
                } else {
                    DiffLinesView(lines: DiffLinesView.git(diff))
                }
                if truncated { Text("Diff truncated at 300 KB.").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}

struct NetworkPanel: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let s = model.s
        Text(s.guardOn
             ? "Everything Claude Code tries to reach goes through a local guard on 127.0.0.1. Only the allowed hosts below are connected; anything else is refused and listed here. (The guard never sees traffic contents — only host and port.)"
             : "The guard is OFF: Claude Code is talking to the network directly. Restart without --no-guard to turn it on.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        SectionLabel(text: "Allowed")
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 6) {
            ForEach(s.allow, id: \.self) { a in
                Text(a).font(.system(.caption, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(Color.green.opacity(0.12)))
            }
        }
        SectionLabel(text: "Connection attempts")
        let rows = s.networkRows
        if rows.isEmpty {
            Text("Nothing yet. Send a message and any connection Claude Code makes will show up here.").foregroundStyle(.secondary)
        }
        ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
            HStack(spacing: 8) {
                Image(systemName: r.allowed ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .foregroundStyle(r.allowed ? Color.green : Color.red)
                    .help(r.allowed ? "allowed" : "blocked")
                Text(r.target)
                    .font(.system(.callout, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(r.target)
                if r.count > 1 { Text("×\(r.count)").font(.caption).foregroundStyle(.secondary) }
                Spacer(minLength: 6)
                if !r.allowed && r.note != "plain http" {
                    Button("Allow") { model.allowHost(r.allowEntry) }
                        .controlSize(.small)
                        .help("Add \(r.allowEntry) to the allow-list")
                }
            }
            .padding(.vertical, 3)
            Rectangle().fill(Theme.border).frame(height: 1)   // a line in the theme's border color
        }
    }
}
#endif
