// The conversation: messages (Markdown answers, tool cards), the live activity while Claude works, and the
// approval cards. Ported from the retired web UI (app.js).

#if canImport(SwiftUI) && canImport(AppKit)
import AppKit
import SwiftUI
import CharnessCore

// MARK: - small shared pieces

enum Palette {
    static let add = Color.green
    static let del = Color.red
    static let warn = Color.orange
    static var codeBackground: Color { Theme.code }
    static var cardBackground: Color { Theme.code }
    static var line: Color { Theme.border }
}

/// Preformatted text (commands, file contents, output), selectable; web addresses in it are links.
struct PreText: View {
    let text: String
    var body: some View {
        RichText(inlines: text.isEmpty ? [.text(" ")] : Markdown.linkify(text), style: .mono)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 6).fill(Palette.codeBackground))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.line))
    }
}

enum DiffKind { case add, del, plain }

/// One line of a diff: whether it was removed, added or kept, and its text (colored, for a language Syntax knows).
struct DiffRow {
    let kind: DiffKind
    let text: AttributedString
}

/// Lines of a diff, as T3 Code and GitHub show them: a red or green tint and a −/+ in the margin for removed and
/// added lines, the code itself in its syntax colors. Lazy so a long diff stays quick.
struct DiffLinesView: View {
    let lines: [DiffRow]
    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(l.kind == .add ? "+" : l.kind == .del ? "−" : " ")
                        .foregroundColor(l.kind == .add ? Palette.add : l.kind == .del ? Palette.del : .clear)
                        .frame(width: 9)
                    Text(l.text.characters.isEmpty ? AttributedString(" ") : l.text)
                        .foregroundColor(Theme.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.system(.callout, design: .monospaced))
                .padding(.horizontal, 6)
                .padding(.vertical, 0.5)
                .background(l.kind == .add ? Palette.add.opacity(0.10) : l.kind == .del ? Palette.del.opacity(0.10) : Color.clear)
            }
        }
        .textSelection(.enabled)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(Palette.codeBackground))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.line))
    }

    /// An Edit tool call as a diff of the file at `path`: only the lines that changed are red or green, all of
    /// them colored as the file's language.
    static func edit(_ old: String, _ new: String, path: String) -> [DiffRow] {
        let lang = Syntax.languageName(forPath: path)
        let oldLines = Syntax.highlightLines(old, language: lang)
        let newLines = Syntax.highlightLines(new, language: lang)
        return EditDiff.lines(old: old, new: new).map { l in
            let tokens = l.kind == .add ? newLines[l.index] : oldLines[l.index]
            return DiffRow(kind: l.kind == .add ? .add : l.kind == .del ? .del : .plain, text: SyntaxColors.line(tokens))
        }
    }

    /// `git diff` output, colored like the Changes panel.
    static func git(_ diff: String) -> [DiffRow] {
        diff.components(separatedBy: "\n").map { l in
            let kind: DiffKind = l.hasPrefix("+") && !l.hasPrefix("+++") ? .add : l.hasPrefix("-") && !l.hasPrefix("---") ? .del : .plain
            // the +, - or space git puts first is drawn in the margin instead
            var text = AttributedString(kind != .plain || l.hasPrefix(" ") ? String(l.dropFirst()) : l)
            if l.hasPrefix("@@") || l.hasPrefix("diff ") || l.hasPrefix("+++") || l.hasPrefix("---") || l.hasPrefix("index ") {
                text[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = Theme.secondaryText
            }
            return DiffRow(kind: kind, text: text)
        }
    }
}

/// Code in the syntax colors (Theme.syntax), for the tool rows.
enum SyntaxColors {
    static func line(_ tokens: [SyntaxToken]) -> AttributedString {
        var out = AttributedString()
        for t in tokens {
            var run = AttributedString(t.text)
            if let c = Theme.syntax[t.kind] { run[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = c }
            out.append(run)
        }
        return out
    }
}

/// What the turn changed in the project, as T3 Code shows it under a reply: "3 files changed  +42 −7", then each
/// file with its counts. Click a file to see its diff, in the file's colors. From git snapshots taken before and
/// after the turn (Checkpoints), so it shows what really changed on disk, by any tool.
struct TurnChangesCard: View {
    let changes: TurnChanges
    /// Prefix of the keys that remember which files are open (in openTools, like the tool rows).
    let key: String
    let openTools: Set<String>
    let toggleTool: (String) -> Void

    var body: some View {
        let count = changes.files.count + changes.more
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text")
                    .foregroundStyle(Theme.secondaryText)
                Text(count == 1 ? "1 file changed" : "\(count) files changed")
                    .font(Theme.font(Theme.uiSize, weight: .medium))
                    .foregroundStyle(Theme.text)
                Spacer(minLength: 8)
                DiffCounts(additions: changes.additions, deletions: changes.deletions)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            ForEach(changes.files, id: \.path) { f in
                let open = openTools.contains(key + ":" + f.path)
                Rectangle().fill(Theme.border).frame(height: 1)
                ChangedFileRow(file: f, open: open) { toggleTool(key + ":" + f.path) }
                if open {
                    ChangedFileDiff(file: f)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 10)
                }
            }
            if changes.more > 0 {
                Rectangle().fill(Theme.border).frame(height: 1)
                Text("and \(changes.more) more (see the Changes panel)")
                    .font(Theme.font(Theme.uiSize - 1))
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
        }
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.chat))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.border))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// "+42 −7" in green and red.
struct DiffCounts: View {
    let additions: Int
    let deletions: Int
    var body: some View {
        HStack(spacing: 6) {
            Text("+\(additions)").foregroundStyle(Palette.add)
            Text("−\(deletions)").foregroundStyle(Palette.del)
        }
        .font(.system(size: Theme.uiSize - 1, design: .monospaced))
        .monospacedDigit()
    }
}

/// One changed file: open/closed chevron, A / M / D, its folder in gray and its name, and its counts.
struct ChangedFileRow: View {
    let file: TurnChanges.File
    let open: Bool
    let toggle: () -> Void

    var body: some View {
        let parts = file.path.split(separator: "/", omittingEmptySubsequences: false)
        let name = parts.last.map(String.init) ?? file.path
        let folder = parts.count > 1 ? parts.dropLast().joined(separator: "/") + "/" : ""
        HStack(spacing: 8) {
            Image(systemName: open ? "chevron.down" : "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Theme.secondaryText)
                .frame(width: 10)
            Text(file.status == "added" ? "A" : file.status == "deleted" ? "D" : "M")
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .foregroundStyle(file.status == "added" ? Palette.add : file.status == "deleted" ? Palette.del : Palette.warn)
                .frame(width: 12)
            (Text(folder).foregroundColor(Theme.secondaryText) + Text(name).foregroundColor(Theme.text))
                .font(Theme.font(Theme.uiSize - 0.5))
                .lineLimit(1)
                .truncationMode(.head)
            Spacer(minLength: 8)
            if file.binary {
                Text("binary").font(Theme.font(Theme.uiSize - 1.5)).foregroundStyle(Theme.secondaryText)
            } else {
                DiffCounts(additions: file.additions, deletions: file.deletions)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .onTapGesture(perform: toggle)
        .help(file.path)
    }
}

/// A changed file's diff: the changed lines in red and green and the lines around them, all in the file's
/// colors; "@@" lines in gray say where each part is.
struct ChangedFileDiff: View {
    let file: TurnChanges.File

    var body: some View {
        let rows = Self.rows(file)
        VStack(alignment: .leading, spacing: 6) {
            if !rows.isEmpty { DiffLinesView(lines: rows) }
            if file.binary {
                Text("Binary file: no diff to show.")
                    .font(Theme.font(Theme.uiSize - 1)).foregroundStyle(Theme.secondaryText)
            } else if rows.isEmpty && !file.cut {
                Text("Only the file's mode changed.")
                    .font(Theme.font(Theme.uiSize - 1)).foregroundStyle(Theme.secondaryText)
            }
            if file.cut {
                Text(rows.isEmpty ? "This diff is too long to show here: see the Changes panel."
                                  : "The rest of this diff is too long to show here: see the Changes panel.")
                    .font(Theme.font(Theme.uiSize - 1)).foregroundStyle(Theme.secondaryText)
            }
        }
    }

    static func rows(_ file: TurnChanges.File) -> [DiffRow] {
        let lang = Syntax.languageName(forPath: file.path)
        func code(_ text: String) -> AttributedString { SyntaxColors.line(Syntax.highlight(text, language: lang)) }
        func gray(_ text: String) -> AttributedString {
            var a = AttributedString(text)
            a[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = Theme.secondaryText
            return a
        }
        return PatchLine.parse(file.patch).compactMap { line in
            switch line {
            case .hunk(let t): return DiffRow(kind: .plain, text: gray(t))
            case .same(let t): return DiffRow(kind: .plain, text: code(t))
            case .del(let t): return DiffRow(kind: .del, text: code(t))
            case .add(let t): return DiffRow(kind: .add, text: code(t))
            case .note(let t): return t.hasPrefix("Binary files ") ? nil : DiffRow(kind: .plain, text: gray(t))
            }
        }
    }
}

/// A file Claude read (a Read tool call): its line numbers in gray and the code in its colors, as an editor shows
/// it. Whatever Claude Code added after the file stays plain under it.
struct ReadFileView: View {
    let path: String
    let file: ReadOutput.Parsed

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(Self.numbered(file, language: Syntax.languageName(forPath: path)))
                .font(.system(.callout, design: .monospaced))
                .foregroundColor(Theme.text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 6).fill(Palette.codeBackground))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.line))
            if !file.rest.isEmpty { PreText(text: file.rest) }
        }
    }

    /// Each line as "  12  code": the number right-aligned in gray, so it stays with its line when a long one wraps.
    static func numbered(_ file: ReadOutput.Parsed, language: String) -> AttributedString {
        let lines = Syntax.highlightLines(file.code, language: language)
        let width = file.numbers.map(\.count).max() ?? 1
        var out = AttributedString()
        for (i, n) in file.numbers.enumerated() {
            if i > 0 { out.append(AttributedString("\n")) }
            var num = AttributedString(String(repeating: " ", count: width - n.count) + n + "  ")
            num[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = Theme.secondaryText
            out.append(num)
            if i < lines.count { out.append(SyntaxColors.line(lines[i])) }
        }
        return out
    }
}

/// A file Claude wrote (a Write tool call): its first lines, colored as its language, in a code box.
struct WrittenFileView: View {
    let path: String
    let content: String
    var body: some View {
        let shown = ClientText.firstLines(content, 60)
        Text(shown.isEmpty ? AttributedString(" ") : CodeBlockView.colored(shown, Syntax.languageName(forPath: path)))
            .font(.system(.callout, design: .monospaced))
            .foregroundColor(Theme.text)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 6).fill(Palette.codeBackground))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.line))
    }
}

struct FileChip: View {
    let name: String
    let size: Int
    var onRemove: (() -> Void)?
    var body: some View {
        HStack(spacing: 4) {
            Text(ClientText.fileIcon(name))
            Text(name).lineLimit(1).truncationMode(.middle).frame(maxWidth: 220, alignment: .leading)
            Text(ClientText.fileSize(size)).foregroundStyle(Theme.secondaryText)
            if let onRemove {
                Button(action: onRemove) { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .help("Remove \(name)")
            }
        }
        .font(.caption)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(Palette.cardBackground))
        .overlay(Capsule().stroke(Palette.line))
        .help(name)
    }
}

// MARK: - tool calls

/// What a tool is about to do (inputView() in app.js): a command, an edit as a diff, a file, a plan, or JSON.
struct ToolInputView: View {
    let name: String
    let input: JSONValue
    /// Claude Code's description of a command, under it. Off in a tool row, whose title already is that description.
    var showDescription = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch name {
            case "Bash":
                PreText(text: "$ " + input.text("command"))
                if showDescription, !input.text("description").isEmpty { Text(input.text("description")).font(.caption).foregroundStyle(Theme.secondaryText) }
            case "Edit":
                pathLabel
                DiffLinesView(lines: DiffLinesView.edit(input.text("old_string"), input.text("new_string"), path: input.text("file_path")))
            case "MultiEdit":
                pathLabel
                ForEach(Array((input.objectValue?["edits"]?.arrayValue ?? []).enumerated()), id: \.offset) { _, e in
                    DiffLinesView(lines: DiffLinesView.edit(e.text("old_string"), e.text("new_string"), path: input.text("file_path")))
                }
            case "Write":
                pathLabel
                WrittenFileView(path: input.text("file_path"), content: input.text("content"))
            case "ExitPlanMode":
                MarkdownView(text: input.text("plan"))
            default:
                PreText(text: input.jsonString(pretty: true))
            }
        }
    }

    private var pathLabel: some View {
        Text(input.text("file_path")).font(.system(.caption, design: .monospaced)).foregroundStyle(Theme.secondaryText).textSelection(.enabled)
    }
}

struct StatusBadge: View {
    let status: String
    var body: some View {
        Group {
            switch status {
            case "running": ProgressView().controlSize(.mini)
            case "ok": Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.add)
            case "error": Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.del)
            case "denied": Image(systemName: "hand.raised.fill").foregroundStyle(Palette.warn)
            default: Text(status).font(.caption).foregroundStyle(.secondary)
            }
        }
        .help(status)
    }
}

enum ToolIcon {
    static func name(_ tool: String) -> String {
        switch tool {
        case "Bash", "BashOutput", "KillShell": return "terminal"
        case "Edit", "MultiEdit", "NotebookEdit": return "pencil"
        case "Write": return "doc.badge.plus"
        case "Read": return "doc.text"
        case "Glob", "Grep", "LS": return "magnifyingglass"
        case "WebFetch", "WebSearch": return "globe"
        case "Task", "Agent": return "person.2"
        case "TodoWrite": return "checklist"
        case "ExitPlanMode": return "list.bullet.clipboard"
        default: return "wrench.and.screwdriver"
        }
    }
}

/// One tool call, as the Claude app shows it: a quiet line saying what Claude did ("List files in the project",
/// "Read Package.swift"). Closed by default; clicking it opens it like an accordion, showing the exact command or
/// input and what came back.
struct ToolCardView: View {
    let call: ToolCall
    let open: Bool
    let toggle: () -> Void
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: toggle) {
                HStack(spacing: 7) {
                    Image(systemName: ToolIcon.name(call.name))
                        .font(.system(size: Theme.uiSize - 1))
                        .frame(width: 16)
                    Text(call.title)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .opacity(hover || open ? 1 : 0)
                    Spacer(minLength: 8)
                    StatusMark(status: call.status)
                }
                .font(Theme.font(Theme.uiSize))
                .foregroundStyle(hover || open ? Theme.text : Theme.secondaryText)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hover = $0 }
            .help(call.summary)
            if open {
                VStack(alignment: .leading, spacing: 8) {
                    ToolInputView(name: call.name, input: call.input, showDescription: false)
                    if let out = call.output, !out.isEmpty {
                        Text(call.status == "error" ? "Error" : "Output")
                            .font(Theme.font(Theme.uiSize - 1.5, weight: .medium))
                            .foregroundStyle(call.status == "error" ? Palette.del : Theme.secondaryText)
                        let shown = out.count > 4000 ? String(out.prefix(4000)) + "\n…" : out
                        if call.name == "Read", call.status != "error", let file = ReadOutput.parse(shown) {
                            ReadFileView(path: call.input.text("file_path"), file: file)
                        } else {
                            PreText(text: shown)
                        }
                    }
                }
                .padding(.leading, 23)   // lines up with the title, past the icon
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: open)
    }
}

/// How a tool call went, kept quiet: a spinner while it runs, nothing once it worked, a mark when it didn't.
struct StatusMark: View {
    let status: String
    var body: some View {
        switch status {
        case "running": ProgressView().controlSize(.mini)
        case "ok", "": EmptyView()
        default: StatusBadge(status: status)
        }
    }
}

// MARK: - messages

/// One message. Equatable so SwiftUI redraws only the messages that changed while an answer streams in.
/// What the reply being written shows in its header: what Claude is doing now, and since when it's been working.
struct LiveStatus: Equatable {
    let now: String?
    let since: Double
}

struct MessageRow: View, Equatable {
    let message: JSONValue
    let openTools: Set<String>
    let toggleTool: (String) -> Void
    /// Set on the reply Claude is still writing.
    var live: LiveStatus? = nil

    static func == (a: MessageRow, b: MessageRow) -> Bool {
        a.message == b.message && a.openTools == b.openTools && a.live == b.live
    }

    var body: some View {
        switch ChatMessage(message) {
        case .user(let text, let files):
            HStack {
                Spacer(minLength: 120)
                VStack(alignment: .trailing, spacing: 6) {
                    if !text.isEmpty {
                        MarkdownView(text: text, user: true)   // Markdown, as in T3 Code
                    }
                    if !files.isEmpty {
                        VStack(alignment: .trailing, spacing: 4) {
                            ForEach(Array(files.enumerated()), id: \.offset) { _, f in FileChip(name: f.name, size: f.size) }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.bubble))
            }
        case .compacted(let text):
            // a divider: what's above it now reaches Claude only as a summary
            HStack(spacing: 10) {
                Rectangle().fill(Theme.border).frame(height: 1)
                Label("Conversation compacted", systemImage: "rectangle.compress.vertical")
                    .font(Theme.font(Theme.uiSize - 1))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize()
                    .help(text)
                Rectangle().fill(Theme.border).frame(height: 1)
            }
            .padding(.vertical, 4)
        case .system(let text):
            Text(text)
                .font(.callout)
                .foregroundStyle(Theme.secondaryText)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .center)
        case .assistant(let blocks, let done):
            // as T3 Code shows a reply: its steps fold under "Working for 12s" while it runs, "Worked for 5.3s" after
            let layout = ReplyLayout(blocks)
            let workKey = "work:" + (Self.firstToolId(layout.work) ?? "")
            let workOpen = openTools.contains(workKey) && !layout.work.isEmpty
            VStack(alignment: .leading, spacing: 0) {
                if !layout.work.isEmpty || live != nil {
                    WorkHeader(title: ClientText.workedFor(done?.ms), live: live, canOpen: !layout.work.isEmpty, open: workOpen) {
                        toggleTool(workKey)
                    }
                    if workOpen {
                        Rectangle().fill(Theme.border).frame(height: 1).padding(.top, 8)
                        StepsView(items: layout.work, openTools: openTools, toggleTool: toggleTool)
                            .padding(.top, 10)
                    }
                    if !layout.answer.isEmpty { Color.clear.frame(height: 12) }
                }
                StepsView(items: layout.answer, openTools: openTools, toggleTool: toggleTool)
                if let changes = TurnChanges(message: message) {
                    TurnChangesCard(changes: changes,
                                    key: "changes:" + (Self.firstToolId(layout.work) ?? Self.firstToolId(layout.answer) ?? ""),
                                    openTools: openTools, toggleTool: toggleTool)
                        .padding(.top, layout.answer.isEmpty && layout.work.isEmpty ? 0 : 14)
                }
                if let d = done {
                    // no dollar amount: on a subscription Claude Code's cost is only an API-price estimate (and it's
                    // the session's running total, not this reply's)
                    let line = ClientText.doneLine(cost: nil, turns: d.turns, ms: d.ms)
                    if !line.isEmpty { Text(line).font(.caption).foregroundStyle(.tertiary).monospacedDigit().padding(.top, 8) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private static func firstToolId(_ items: [ReplyLayout.Item]) -> String? {
        for item in items {
            switch item {
            case .tool(let c): return c.id
            case .group(_, let calls): if let c = calls.first { return c.id }
            case .text: continue
            }
        }
        return nil
    }
}

/// What an empty thread shows, as the Claude app does: the chat icon in a gray circle, a title and a line under it.
struct NewThreadPlaceholder: View {
    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "bubble.left.and.text.bubble.right")
                .font(.system(size: 26, weight: .regular))
                .foregroundStyle(Theme.text)
                .frame(width: 72, height: 72)
                .background(Circle().fill(Theme.selection.opacity(0.6)))
                .padding(.bottom, 22)
            Text("Start a chat with Claude")
                .font(Theme.font(14, weight: .medium))
                .foregroundStyle(Theme.text)
                .padding(.bottom, 10)
            Text("Ask Claude to inspect the code, explain the results, or make a change.")
                .font(Theme.font(12))
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .frame(maxWidth: 280)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Tells whether the scroll view it's in is more than `threshold` points from its end. It watches the AppKit scroll
/// view directly (every scroll, and the content growing or shrinking): SwiftUI's geometry reports don't follow
/// scrolling with the mouse or trackpad reliably.
struct ScrollEndWatcher: NSViewRepresentable {
    let threshold: CGFloat
    let onChange: (Bool) -> Void

    final class Probe: NSView {
        var threshold: CGFloat = 240
        var onChange: ((Bool) -> Void)?
        private var last: Bool?
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let scroll = enclosingScrollView else { return }
            let clip = scroll.contentView
            clip.postsBoundsChangedNotifications = true
            observers.append(NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip,
                                                                    queue: .main) { [weak self] _ in self?.check() })
            if let doc = scroll.documentView {
                doc.postsFrameChangedNotifications = true
                observers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: doc,
                                                                        queue: .main) { [weak self] _ in self?.check() })
            }
            check()
        }

        func check() {
            guard let scroll = enclosingScrollView, let doc = scroll.documentView else { return }
            let visible = scroll.contentView.bounds
            let fromEnd = doc.isFlipped ? doc.frame.height - visible.maxY : visible.minY
            let away = fromEnd > threshold
            guard away != last else { return }
            last = away
            DispatchQueue.main.async { [weak self] in self?.onChange?(away) }
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }

    func makeNSView(context: Context) -> Probe {
        let p = Probe()
        p.threshold = threshold
        p.onChange = onChange
        return p
    }

    func updateNSView(_ p: Probe, context: Context) {
        p.threshold = threshold
        p.onChange = onChange
        p.check()
    }
}

// MARK: - the work log

/// "Worked for 5.3s ⌄", or while Claude works "Working for 12s ⌄  Running a command…": opens and closes the
/// reply's steps.
struct WorkHeader: View {
    let title: String
    var live: LiveStatus? = nil
    var canOpen = true
    let open: Bool
    let toggle: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 6) {
                if let live {
                    ProgressView().controlSize(.mini)
                    TimelineView(.periodic(from: Date(), by: 1)) { ctx in
                        Text("Working for " + ClientText.elapsed(since: live.since, now: ctx.date.timeIntervalSince1970 * 1000))
                            .monospacedDigit()
                    }
                } else {
                    Text(title)
                }
                if canOpen {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(open ? 0 : -90))
                }
                if let now = live?.now, !now.isEmpty {
                    Text(now)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.leading, 6)
                }
            }
            .font(Theme.font(Theme.uiSize))
            .foregroundStyle(hover && canOpen ? Theme.text : Theme.secondaryText)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .disabled(!canOpen)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.15), value: open)
    }
}

/// A reply's text and steps, top to bottom: steps one after another sit close together, text gets more room.
struct StepsView: View {
    let items: [ReplyLayout.Item]
    let openTools: Set<String>
    let toggleTool: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                Group {
                    switch item {
                    case .text(let t):
                        MarkdownView(text: t)
                    case .tool(let call):
                        ToolCardView(call: call, open: openTools.contains(call.id)) { toggleTool(call.id) }
                    case .group(let title, let calls):
                        ToolGroupView(title: title, calls: calls, openTools: openTools, toggleTool: toggleTool)
                    }
                }
                .padding(.top, i == 0 ? 0 : (item.isStep && items[i - 1].isStep ? 8 : 12))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Steps in a row under one line: "Ran 2 commands, read a file", and the time they started on the right.
struct ToolGroupView: View {
    let title: String
    let calls: [ToolCall]
    let openTools: Set<String>
    let toggleTool: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 7) {
                Image(systemName: Self.icon(calls))
                    .font(.system(size: Theme.uiSize - 1))
                    .frame(width: 16)
                    .foregroundStyle(Theme.secondaryText)
                Text(title)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let at = calls.first?.at {
                    Text(Self.time(at))
                        .font(Theme.font(Theme.uiSize - 1.5))
                        .foregroundStyle(Theme.secondaryText)
                        .monospacedDigit()
                }
            }
            .font(Theme.font(Theme.uiSize))
            .padding(.bottom, 2)
            ForEach(calls, id: \.id) { call in
                ToolCardView(call: call, open: openTools.contains(call.id)) { toggleTool(call.id) }
            }
        }
    }

    /// The tools' own icon if they're all the same kind, a generic one otherwise.
    private static func icon(_ calls: [ToolCall]) -> String {
        let names = Set(calls.map { ToolIcon.name($0.name) })
        return names.count == 1 ? names.first! : "square.stack"
    }

    private static let today: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("jmm")
        return f
    }()
    private static let otherDay: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("Mdjmm")
        return f
    }()

    /// "12:23 AM" today, "11/21 12:23 AM" another day (in the Mac's own date format).
    static func time(_ ms: Double) -> String {
        let d = Date(timeIntervalSince1970: ms / 1000)
        return (Calendar.current.isDateInToday(d) ? today : otherDay).string(from: d)
    }
}

// MARK: - live activity and approvals

struct ActivityView: View {
    let activity: Activity?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(activity == nil ? "Working…" : (activity?.now ?? "Finishing…"))
                Spacer()
                if let since = activity?.since, since > 0 {
                    TimelineView(.periodic(from: Date(), by: 1)) { ctx in
                        Text(ClientText.elapsed(since: since, now: ctx.date.timeIntervalSince1970 * 1000))
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
            }
            ForEach(Array((activity?.steps ?? []).enumerated()), id: \.offset) { _, st in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(st.status == "ok" ? "✓" : st.status == "error" ? "✗" : "•")
                        .foregroundColor(st.status == "ok" ? Palette.add : st.status == "error" ? Palette.del : .secondary)
                    Text(st.text).lineLimit(1).truncationMode(.middle).foregroundColor(st.status == "running" ? .primary : .secondary)
                }
                .font(.callout)
                .padding(.leading, st.sub ? 18 : 0)
            }
        }
        .padding(.vertical, 4)
    }
}

struct PermissionCard: View {
    let perm: PendingPermission
    let answer: (Bool) -> Void

    var body: some View {
        let plan = perm.tool == "ExitPlanMode"
        VStack(alignment: .leading, spacing: 10) {
            Text(plan ? "Claude has a plan — approve it?" : (perm.title ?? "Claude wants to use \(perm.tool)"))
                .font(.headline)
            if let d = perm.description, !d.isEmpty { Text(d).foregroundStyle(Theme.secondaryText) }
            ToolInputView(name: perm.tool, input: perm.input)
            HStack(spacing: 10) {
                if perm.defaultToNo {
                    Button(plan ? "Approve plan" : "Allow") { answer(true) }.buttonStyle(.bordered)
                    Button(plan ? "Keep planning" : "Deny") { answer(false) }.buttonStyle(.borderedProminent)
                } else {
                    Button(plan ? "Approve plan" : "Allow") { answer(true) }.buttonStyle(.borderedProminent)
                    Button(plan ? "Keep planning" : "Deny") { answer(false) }.buttonStyle(.bordered)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Palette.warn.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Palette.warn.opacity(0.6)))
    }
}

// MARK: - the scrolling conversation

/// Where the conversation's content ends (in the scroll view's visible area) and how tall it is.
private struct ContentMetrics: Equatable {
    var top: CGFloat = 0
    var bottom: CGFloat = 0
    var height: CGFloat = 0
}

private struct ContentMetricsKey: PreferenceKey {
    static var defaultValue = ContentMetrics()
    static func reduce(value: inout ContentMetrics, nextValue: () -> ContentMetrics) { value = nextValue() }
}

struct ConversationView: View {
    @ObservedObject var model: AppModel
    /// Follow new content only while the view is (nearly) at the bottom, like app.js's `stick`. Only scrolling
    /// by the user changes it: content growing at the bottom must not count as "scrolled away".
    @State private var stick = true
    @State private var lastHeight: CGFloat = 0
    @State private var lastTop: CGFloat = 0
    /// After you send a message: it's kept at the top (as in the Claude app) and the reply grows below it, with
    /// room under it so it can get to the top, and the view doesn't follow the bottom. Ends with another thread.
    @State private var pinned = false
    /// Your message was sent but hasn't shown up yet; when it does, it's scrolled to the top.
    @State private var pendingTop = false
    /// Scrolled up, away from the end: shows the ↓ button above the message box.
    @State private var awayFromEnd = false

    var body: some View {
        let s = model.s
        if !model.ready || model.loadingThread {
            ProgressView().controlSize(.regular)
        } else if let cur = s.current, !(cur.messages.isEmpty && !s.busy.contains(cur.thread.id) && s.currentPerms.isEmpty) {
            conversation
        } else if s.current != nil {
            NewThreadPlaceholder()
        } else if s.projects.isEmpty {
            ContentUnavailableView {
                Label("Welcome to Charness", systemImage: "folder.badge.plus")
            } description: {
                Text("Add a project folder to begin. Claude works inside that folder only.")
            } actions: {
                Button("Add Project…") { model.chooseProjectFolder() }
            }
        } else {
            ContentUnavailableView {
                Label("No Thread Open", systemImage: "bubble.left.and.bubble.right")
            } description: {
                Text("Pick a thread in the sidebar, or start a new one.")
            } actions: {
                Button("New Thread") { model.newThreadHere() }
            }
        }
    }

    private var conversation: some View {
        GeometryReader { outer in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        content(outer.size.height)
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    // how far from the end the view is, read from the scroll view itself (on every scroll)
                    .background(ScrollEndWatcher(threshold: 240) { away in
                        if away != awayFromEnd { awayFromEnd = away }
                    })
                    .background(GeometryReader { g in
                        let f = g.frame(in: .named("conversation"))
                        Color.clear.preference(key: ContentMetricsKey.self, value: ContentMetrics(top: f.minY, bottom: f.maxY, height: f.height))
                    })
                    .padding(.horizontal, 32)
                    .padding(.top, 28)
                    .padding(.bottom, 12)
                    .frame(maxWidth: Theme.columnWidth + 64)
                    .frame(maxWidth: .infinity)
                }
                .scrollContentBackground(.hidden)
                .coordinateSpace(name: "conversation")
                // ↓ above the message box while you're up in the conversation: back to the very end, following again
                .overlay(alignment: .bottom) {
                    if awayFromEnd {
                        Button {
                            pinned = false
                            stick = true
                            DispatchQueue.main.async {
                                withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo("bottom", anchor: .bottom) }
                            }
                        } label: {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.text)
                                .frame(width: 32, height: 32)
                                .background(Circle().fill(Theme.chat))
                                .overlay(Circle().strokeBorder(Theme.border))
                                .shadow(color: .black.opacity(0.08), radius: 4, y: 1)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help("Scroll to the end")
                        .padding(.bottom, 10)
                        .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.15), value: awayFromEnd)
                .onPreferenceChange(ContentMetricsKey.self) { m in
                    let fromBottom = m.bottom - outer.size.height
                    let grew = abs(m.height - lastHeight) > 0.5
                    // The content's top moving down while it didn't shrink means the user scrolled up: stop
                    // following. (Growth at the bottom leaves the top where it is; a shrink can move it.)
                    if m.top > lastTop + 2 && m.height >= lastHeight - 0.5 { stick = false }
                    if fromBottom < 80 { stick = true }          // back at the bottom: follow again

                    lastTop = m.top
                    lastHeight = m.height
                    // new content while following (an answer streaming in, a tool card, the activity): keep up;
                    // but not after you sent a message: then it stays at the top and you read the reply downwards
                    if grew && stick && !pinned { DispatchQueue.main.async { proxy.scrollTo("bottom", anchor: .bottom) } }
                }
                .onChange(of: model.sentRequest) { _, _ in
                    pinned = true
                    pendingTop = true
                    stick = false
                }
                .onChange(of: model.s.current?.messages.count ?? 0) { _, _ in
                    guard pendingTop, model.s.current?.messages.last?.objectValue?["role"]?.stringValue == "user" else { return }
                    pendingTop = false
                    DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("turnTop", anchor: .top) } }
                    // and again once the room below it has been laid out
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("turnTop", anchor: .top) } }
                }
                .onChange(of: model.s.current?.thread.id) { _, _ in
                    pinned = false
                    pendingTop = false
                }
                .onChange(of: model.scrollRequest) { _, _ in
                    stick = true
                    DispatchQueue.main.async { proxy.scrollTo("bottom", anchor: .bottom) }
                    // and again once whatever caused it (a sent message, an approval card) has been laid out
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { proxy.scrollTo("bottom", anchor: .bottom) }
                }
                .onAppear { DispatchQueue.main.async { proxy.scrollTo("bottom", anchor: .bottom) } }
            }
        }
    }

    /// The messages; after you've sent one here, your latest message and everything after it are a block at least
    /// as tall as the view (`height`), so that message can sit at the top with the reply growing below it.
    @ViewBuilder private func content(_ height: CGFloat) -> some View {
        let s = model.s
        if let cur = s.current {
            let busy = s.busy.contains(cur.thread.id)
            let last = cur.messages.count - 1
            // while Claude writes its reply, the reply's own header says what it's doing (its steps folded under
            // it); the separate activity line only shows before the reply has started
            let replying = busy && last >= 0 && cur.messages[last].objectValue?["role"]?.stringValue == "assistant"
            let live = replying ? liveStatus(cur.messages, s.activity[cur.thread.id]) : nil
            let lastAsked = cur.messages.lastIndex { $0.objectValue?["role"]?.stringValue == "user" } ?? cur.messages.count
            let split = pinned ? lastAsked : cur.messages.count
            let all = Array(cur.messages.enumerated())
            ForEach(all.prefix(split), id: \.offset) { i, m in
                MessageRow(message: m, openTools: model.openTools, toggleTool: { model.toggleTool($0) },
                           live: i == last ? live : nil)
                    .equatable()
            }
            VStack(alignment: .leading, spacing: 0) {
                // where "your message at the top" scrolls to: a little room above the message
                Color.clear.frame(height: pinned ? 16 : 0).id("turnTop")
                VStack(alignment: .leading, spacing: 24) {
                    ForEach(all.dropFirst(split), id: \.offset) { i, m in
                        MessageRow(message: m, openTools: model.openTools, toggleTool: { model.toggleTool($0) },
                                   live: i == last ? live : nil)
                            .equatable()
                    }
                    if busy && !replying {
                        ActivityView(activity: s.activity[cur.thread.id])
                    }
                    ForEach(s.currentPerms, id: \.id) { p in
                        PermissionCard(perm: p) { model.answer(p, allow: $0) }
                    }
                }
            }
            .frame(minHeight: pinned ? max(0, height - 40) : 0, alignment: .top)
        }
    }

    /// The reply's live header: what Claude is doing, and since the message that started this turn.
    private func liveStatus(_ messages: [JSONValue], _ activity: Activity?) -> LiveStatus {
        let asked = messages.last(where: { $0.objectValue?["role"]?.stringValue == "user" })?.objectValue?["ts"]?.doubleValue
        return LiveStatus(now: activity?.now, since: asked ?? activity?.since ?? Date().timeIntervalSince1970 * 1000)
    }
}
#endif
