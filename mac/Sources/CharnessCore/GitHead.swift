// The branch a project's folder is on, for the sidebar, read straight from git's own HEAD file: no git process (one
// per project was slow, and timed out when several ran at once). Read-only, and only these small files are read.

import Foundation

public enum GitHead {
    /// The current branch of the repository `folder` is in ("main", "feature/x"), looking in the folder and then
    /// its parents for `.git`; nil if it isn't in a repository, or the repository is on no branch (a detached HEAD).
    public static func branch(atFolder folder: String) -> String? {
        guard let head = headFile(from: folder),
              let text = try? String(contentsOfFile: head, encoding: .utf8) else { return nil }
        let line = text.split(separator: "\n").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        let prefix = "ref: refs/heads/"
        guard line.hasPrefix(prefix) else { return nil }   // a commit id: detached
        let name = String(line.dropFirst(prefix.count))
        return name.isEmpty ? nil : name
    }

    /// The HEAD file of the repository a folder is in: `.git/HEAD`, or, where `.git` is a file (a worktree or a
    /// submodule), the HEAD in the folder it points to.
    static func headFile(from folder: String) -> String? {
        let fm = FileManager.default
        var dir = URL(fileURLWithPath: folder, isDirectory: true).standardizedFileURL
        for _ in 0..<64 {
            let git = dir.appendingPathComponent(".git")
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: git.path, isDirectory: &isDir) {
                if isDir.boolValue { return git.appendingPathComponent("HEAD").path }
                guard let text = try? String(contentsOf: git, encoding: .utf8),
                      let line = text.split(separator: "\n").first, line.hasPrefix("gitdir:") else { return nil }
                let target = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
                let gitDir = target.hasPrefix("/") ? URL(fileURLWithPath: target) : dir.appendingPathComponent(target)
                return gitDir.standardizedFileURL.appendingPathComponent("HEAD").path
            }
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path { return nil }
            dir = parent
        }
        return nil
    }
}
