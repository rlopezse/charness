// What a turn changed in the project, shown in the chat under Claude's reply (as T3 Code does): git snapshots of
// the project's files when the turn starts and when it ends, and the diff between the two.
//
// T3 Code keeps its snapshots in the repo itself. Charness never writes to the user's repo: a snapshot's files
// go to its own object store, ~/.charness/checkpoints/<thread>/objects (0700), and git reads the repo's objects
// through GIT_ALTERNATE_OBJECT_DIRECTORIES without writing any. The staging is done in a copy of the repo's index
// there too (GIT_INDEX_FILE), so the user's index, refs and working tree are never touched. The store goes with
// the thread.

import Foundation

// MARK: - running git

/// Runs git the hardened way the Changes panel always has: no fsmonitor (a hook that runs a program), no pager,
/// no prompts, no optional locks, the child's allow-listed environment, output capped at 4 MB, 10 s at most.
public struct GitRunner {
    public let executable: String
    public let environment: [String: String]

    public init(executable: String, environment: [String: String]) {
        self.executable = executable
        self.environment = environment
    }

    public func run(_ cwd: String, _ args: [String], env extra: [String: String] = [:]) -> (ok: Bool, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = ["-c", "core.fsmonitor=false", "-c", "core.pager=cat", "-c", "core.quotePath=false"] + args
        p.currentDirectoryURL = URL(fileURLWithPath: cwd, isDirectory: true)
        var env = environment
        env["GIT_OPTIONAL_LOCKS"] = "0"
        env["GIT_TERMINAL_PROMPT"] = "0"
        for (k, v) in extra { env[k] = v }
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return (false, "") }
        var data = Data()
        var tooBig = false
        let reader = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            while true {
                let chunk = out.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                if data.count + chunk.count > 4 * 1024 * 1024 { tooBig = true; p.terminate() } else { data += chunk }
            }
            reader.signal()
        }
        let timedOut = reader.wait(timeout: .now() + 10) == .timedOut
        if timedOut { p.terminate(); _ = reader.wait(timeout: .now() + 2) }
        p.waitUntilExit()
        let ok = !timedOut && !tooBig && p.terminationReason == .exit && p.terminationStatus == 0
        return (ok, String(decoding: data, as: UTF8.self))
    }
}

// MARK: - snapshots

public struct Checkpoints {
    public let root: String
    let git: GitRunner

    public init(home: URL, git: GitRunner) {
        root = home.path + "/checkpoints"
        self.git = git
    }

    /// The thread's store. Thread ids are lowercase hex (checked by the caller), so this stays in root.
    public func dir(_ threadId: String) -> String { root + "/" + threadId }

    /// Deletes the thread's snapshots (when the thread or its project is deleted).
    public func removeAll(_ threadId: String) {
        try? FileManager.default.removeItem(atPath: dir(threadId))
    }

    /// Where the snapshots of a folder's repo are made: its top folder, and the git environment that writes to
    /// the thread's store and only reads the repo. Nil if the folder isn't in a git repo.
    func place(_ threadId: String, _ folder: String) -> (top: String, env: [String: String], repoIndex: String)? {
        let info = git.run(folder, ["rev-parse", "--show-toplevel", "--git-path", "objects", "--git-path", "index"])
        let lines = info.out.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard info.ok, lines.count >= 3, !lines[0].isEmpty else { return nil }
        func absolute(_ p: String) -> String { p.hasPrefix("/") ? p : folder + "/" + p }
        let repoObjects = absolute(lines[1])
        guard !repoObjects.contains(":") else { return nil }   // the alternates list is split at ':'
        let mine = dir(threadId)
        let fm = FileManager.default
        do {
            try fm.createDirectory(atPath: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.createDirectory(atPath: mine + "/objects", withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: mine)
        } catch { return nil }
        let env = ["GIT_INDEX_FILE": mine + "/index",
                   "GIT_OBJECT_DIRECTORY": mine + "/objects",
                   "GIT_ALTERNATE_OBJECT_DIRECTORIES": repoObjects]
        return (lines[0], env, absolute(lines[2]))
    }

    /// Past these, untracked files (a big folder missing from .gitignore, a video) make no snapshot: copying them
    /// into the store would be slow and big, every turn.
    public static let maxUntrackedFiles = 5000
    public static let maxUntrackedFileBytes: Int64 = 50 * 1024 * 1024
    public static let maxUntrackedBytes: Int64 = 200 * 1024 * 1024

    /// A snapshot of every file git would see in the folder's repo (tracked, and untracked ones it doesn't
    /// ignore), as a tree id. Nil if the folder isn't in a git repo, has too much untracked, or git failed.
    public func snapshot(thread threadId: String, folder: String) -> String? {
        guard let (top, env, repoIndex) = place(threadId, folder) else { return nil }
        let untracked = git.run(top, ["ls-files", "--others", "--exclude-standard", "-z"])
        guard untracked.ok else { return nil }
        let names = untracked.out.split(separator: "\0")
        guard names.count <= Self.maxUntrackedFiles else { return nil }
        var total: Int64 = 0
        for n in names {
            var st = stat()
            guard lstat(top + "/" + n, &st) == 0 else { continue }
            let size = Int64(st.st_size)
            total += size
            if size > Self.maxUntrackedFileBytes || total > Self.maxUntrackedBytes { return nil }
        }
        let index = env["GIT_INDEX_FILE"]!
        let fm = FileManager.default
        let staging = ["-c", "core.splitIndex=false", "-c", "core.untrackedCache=false", "add", "-A"]
        // from a copy of the repo's index, git only reads again the files that changed since it was written
        try? fm.removeItem(atPath: index)
        var staged = false
        if fm.fileExists(atPath: repoIndex), (try? fm.copyItem(atPath: repoIndex, toPath: index)) != nil {
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: index)
            staged = git.run(top, staging, env: env).ok
        }
        if !staged {
            // no index yet, or one this copy can't use (a split index): start from the last commit, or from nothing
            try? fm.removeItem(atPath: index)
            if git.run(top, ["rev-parse", "--verify", "--quiet", "HEAD"]).ok {
                guard git.run(top, ["read-tree", "HEAD"], env: env).ok else { return nil }
            }
            guard git.run(top, staging, env: env).ok else { return nil }
        }
        let tree = git.run(top, ["write-tree"], env: env)
        let id = tree.out.trimmingCharacters(in: .whitespacesAndNewlines)
        return tree.ok && !id.isEmpty ? id : nil
    }

    /// What changed between two snapshots of the folder's repo; nil when nothing did (or git failed).
    public func changes(thread threadId: String, folder: String, from: String, to: String) -> TurnChanges? {
        guard from != to, let (top, env, _) = place(threadId, folder) else { return nil }
        let base = ["diff", "--no-color", "--no-ext-diff", "--no-textconv", "--no-renames"]
        let numstat = git.run(top, base + ["--numstat", "-z", from, to], env: env)
        let status = git.run(top, base + ["--name-status", "-z", from, to], env: env)
        guard numstat.ok, status.ok, !numstat.out.isEmpty else { return nil }
        let patch = git.run(top, base + [from, to], env: env)
        return TurnChanges.build(numstat: numstat.out, nameStatus: status.out, patch: patch.ok ? patch.out : "",
                                 patchCut: !patch.ok)
    }
}

// MARK: - what a turn changed

/// The files a turn changed, with their diffs, as kept on the reply ("changes" on the message).
public struct TurnChanges: Equatable {
    public struct File: Equatable {
        public var path: String
        /// "added", "deleted" or "modified".
        public var status: String
        public var additions: Int
        public var deletions: Int
        public var binary: Bool
        /// The file's part of `git diff` (from its "diff --git" line), "" if it was too long to keep.
        public var patch: String
        /// Its diff was too long to keep whole: `patch` is cut (or empty).
        public var cut: Bool

        public init(path: String, status: String, additions: Int, deletions: Int, binary: Bool, patch: String, cut: Bool) {
            self.path = path
            self.status = status
            self.additions = additions
            self.deletions = deletions
            self.binary = binary
            self.patch = patch
            self.cut = cut
        }
    }

    public var files: [File]
    /// More files changed than are listed.
    public var more: Int

    public var additions: Int { files.reduce(0) { $0 + $1.additions } }
    public var deletions: Int { files.reduce(0) { $0 + $1.deletions } }

    public init(files: [File], more: Int = 0) {
        self.files = files
        self.more = more
    }

    /// Kept at most: files listed, lines of one file's diff, characters of all the diffs together.
    public static let maxFiles = 200
    public static let maxPatchLines = 1500
    public static let maxPatchChars = 400_000

    /// From `git diff --numstat -z`, `--name-status -z` and the plain diff, all with --no-renames (so the three
    /// list the same files in the same order, one diff section each).
    public static func build(numstat: String, nameStatus: String, patch: String, patchCut: Bool = false) -> TurnChanges {
        // numstat -z: "added\tdeleted\tpath\0" ("-\t-\tpath" for a binary file)
        var counts: [(path: String, add: Int, del: Int, binary: Bool)] = []
        for rec in numstat.split(separator: "\0", omittingEmptySubsequences: true) {
            let parts = rec.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { continue }
            let binary = parts[0] == "-" && parts[1] == "-"
            counts.append((String(parts[2]), Int(parts[0]) ?? 0, Int(parts[1]) ?? 0, binary))
        }
        // name-status -z: "M\0path\0"
        var statusOf: [String: String] = [:]
        let ns = nameStatus.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        var k = 0
        while k + 1 < ns.count {
            let s = ns[k]
            statusOf[ns[k + 1]] = s.hasPrefix("A") ? "added" : s.hasPrefix("D") ? "deleted" : "modified"
            k += 2
        }
        let sections = splitPatch(patch)
        var files: [File] = []
        var budget = maxPatchChars
        for (i, c) in counts.enumerated() where i < maxFiles {
            var section = i < sections.count ? sections[i] : ""
            var cut = patchCut || i >= sections.count
            let lines = section.split(separator: "\n", omittingEmptySubsequences: false)
            if lines.count > maxPatchLines {
                section = lines.prefix(maxPatchLines).joined(separator: "\n")
                cut = true
            }
            if section.count > budget {
                section = ""
                cut = true
            }
            budget -= section.count
            files.append(File(path: c.path, status: statusOf[c.path] ?? "modified", additions: c.add, deletions: c.del,
                              binary: c.binary, patch: section, cut: cut))
        }
        return TurnChanges(files: files, more: max(0, counts.count - maxFiles))
    }

    /// A diff cut into its files' sections, each from its "diff --git" line.
    public static func splitPatch(_ patch: String) -> [String] {
        var out: [String] = []
        var current: [Substring] = []
        for line in patch.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("diff --git ") {
                if !current.isEmpty { out.append(current.joined(separator: "\n")) }
                current = [line]
            } else if !current.isEmpty {
                current.append(line)
            }
        }
        if !current.isEmpty {
            while current.last?.isEmpty == true { current.removeLast() }
            out.append(current.joined(separator: "\n"))
        }
        return out
    }

    // MARK: kept on the message

    public init?(message: JSONValue) {
        guard let raw = message.objectValue?["changes"], let list = raw.objectValue?["files"]?.arrayValue, !list.isEmpty
        else { return nil }
        files = list.map { f in
            let o = f.objectValue ?? JSONObject()
            return File(path: f.text("path"), status: o["status"]?.stringValue ?? "modified",
                        additions: Int(o["additions"]?.doubleValue ?? 0), deletions: Int(o["deletions"]?.doubleValue ?? 0),
                        binary: o["binary"]?.boolValue ?? false, patch: f.text("patch"), cut: o["cut"]?.boolValue ?? false)
        }
        more = Int(raw.objectValue?["more"]?.doubleValue ?? 0)
    }

    public var json: JSONValue {
        var o: JSONObject = ["files": .array(files.map { f in
            var e: JSONObject = ["path": .string(f.path), "status": .string(f.status),
                                 "additions": .number(Double(f.additions)), "deletions": .number(Double(f.deletions))]
            if f.binary { e["binary"] = .bool(true) }
            e["patch"] = .string(f.patch)
            if f.cut { e["cut"] = .bool(true) }
            return .object(e)
        })]
        if more > 0 { o["more"] = .number(Double(more)) }
        return .object(o)
    }
}

// MARK: - a file's diff, line by line

public enum PatchLine: Equatable {
    /// "@@ -3,7 +3,8 @@ func x()": where the next lines are.
    case hunk(String)
    case same(String)
    case del(String)
    case add(String)
    /// "\ No newline at end of file", "Binary files … differ".
    case note(String)

    /// A file's diff section as lines to show: its headers ("diff --git", "index", "---", "+++", modes) left out.
    public static func parse(_ section: String) -> [PatchLine] {
        var out: [PatchLine] = []
        var inHunk = false
        for raw in section.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if line.hasPrefix("@@") {
                inHunk = true
                out.append(.hunk(line))
            } else if !inHunk {
                if line.hasPrefix("Binary files ") { out.append(.note(line)) }
            } else if line.hasPrefix("+") {
                out.append(.add(String(line.dropFirst())))
            } else if line.hasPrefix("-") {
                out.append(.del(String(line.dropFirst())))
            } else if line.hasPrefix(" ") {
                out.append(.same(String(line.dropFirst())))
            } else if line.hasPrefix("\\") {
                out.append(.note(line))
            } else if line.isEmpty {
                continue
            }
        }
        return out
    }
}
