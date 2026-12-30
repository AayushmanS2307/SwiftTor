import Foundation

/// Recursive folder/file tree node used by `FilesTab` for collapsible multi-file browsing.
public struct FileTreeNode: Sendable, Identifiable, Equatable {
    public let id: String
    public let name: String
    public let relativePath: String
    public let isFolder: Bool
    /// Non-nil for leaf files.
    public let fileIndex: Int?
    /// All leaf file indices contained under this node (single element for files, subtree for folders).
    public let leafIndices: [Int]
    public let totalLength: Int64
    public let completedBytes: Int64
    public let prioritySummary: FilePriority
    public var children: [FileTreeNode]

    public var progress: Double {
        guard totalLength > 0 else { return 1.0 }
        return min(1.0, Double(completedBytes) / Double(totalLength))
    }

    public var isAllSkipped: Bool {
        prioritySummary == .skip
    }
}

public struct FileTreeLeafInput: Sendable, Equatable {
    public let fileIndex: Int
    public let pathComponents: [String]
    public let length: Int64
    public let completedBytes: Int64
    public let priority: FilePriority

    public init(fileIndex: Int, pathComponents: [String], length: Int64, completedBytes: Int64, priority: FilePriority) {
        self.fileIndex = fileIndex
        self.pathComponents = pathComponents
        self.length = length
        self.completedBytes = completedBytes
        self.priority = priority
    }
}

public enum FileTreeBuilder {
    public static func build(from files: [FileTreeLeafInput], filter: String = "") -> [FileTreeNode] {
        let trimmed = filter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = trimmed.isEmpty
            ? files
            : files.filter { $0.pathComponents.joined(separator: "/").lowercased().contains(trimmed) }

        final class MutableFolder {
            let name: String
            let path: String
            var folders: [String: MutableFolder] = [:]
            var leaves: [FileTreeLeafInput] = []

            init(name: String, path: String) {
                self.name = name
                self.path = path
            }
        }

        let root = MutableFolder(name: "", path: "")
        for file in filtered {
            var current = root
            if file.pathComponents.count > 1 {
                for segment in file.pathComponents.dropLast() {
                    let nextPath = current.path.isEmpty ? segment : "\(current.path)/\(segment)"
                    if let existing = current.folders[segment] {
                        current = existing
                    } else {
                        let created = MutableFolder(name: segment, path: nextPath)
                        current.folders[segment] = created
                        current = created
                    }
                }
            }
            current.leaves.append(file)
        }

        func freeze(_ folder: MutableFolder) -> [FileTreeNode] {
            var nodes: [FileTreeNode] = []
            for key in folder.folders.keys.sorted() {
                let sub = folder.folders[key]!
                let children = freeze(sub)
                let indices = children.flatMap(\.leafIndices)
                let totalLen = children.reduce(Int64(0)) { $0 + $1.totalLength }
                let done = children.reduce(Int64(0)) { $0 + $1.completedBytes }
                let maxPrio = children.map(\.prioritySummary).max() ?? .skip
                nodes.append(FileTreeNode(
                    id: "dir:\(sub.path)",
                    name: sub.name,
                    relativePath: sub.path,
                    isFolder: true,
                    fileIndex: nil,
                    leafIndices: indices,
                    totalLength: totalLen,
                    completedBytes: done,
                    prioritySummary: maxPrio,
                    children: children
                ))
            }
            for leaf in folder.leaves.sorted(by: { ($0.pathComponents.last ?? "") < ($1.pathComponents.last ?? "") }) {
                let rel = leaf.pathComponents.joined(separator: "/")
                nodes.append(FileTreeNode(
                    id: "file:\(leaf.fileIndex)",
                    name: leaf.pathComponents.last ?? rel,
                    relativePath: rel,
                    isFolder: false,
                    fileIndex: leaf.fileIndex,
                    leafIndices: [leaf.fileIndex],
                    totalLength: leaf.length,
                    completedBytes: leaf.completedBytes,
                    prioritySummary: leaf.priority,
                    children: []
                ))
            }
            return nodes
        }

        return freeze(root)
    }
}
