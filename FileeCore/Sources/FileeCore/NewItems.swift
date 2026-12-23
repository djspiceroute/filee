import Foundation

/// What New ▾ offers besides the built-in kinds (roadmap item 19, SPEC 5.5): the person's own templates, any file or
/// folder in ~/.filee/templates, and a typed name with any extension.
public enum NewItems {
    public struct Template: Equatable, Sendable {
        public let path: String
        /// The menu's words: the name without its extension, or whole when 2 templates differ only by extension.
        public let title: String
        public let isFolder: Bool
    }

    /// The templates in `folder`, A to Z. Invisible items (.DS_Store) and links that lead nowhere are left out.
    public static func templates(in folder: String) -> [Template] {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: folder)) ?? []).filter { !$0.hasPrefix(".") }
        let found: [(name: String, stem: String, isFolder: Bool)] = names.compactMap { name in
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: (folder as NSString).appendingPathComponent(name), isDirectory: &isDir) else { return nil }
            let (stem, ext) = parts(name, isFolder: isDir.boolValue)
            // A package (a .pages or .key folder) reads as a file.
            return (name, stem, isDir.boolValue && ext.isEmpty)
        }
        var count: [String: Int] = [:]
        for f in found { count[f.stem.lowercased(), default: 0] += 1 }
        return found
            .map { Template(path: (folder as NSString).appendingPathComponent($0.name),
                            title: count[$0.stem.lowercased()] == 1 ? $0.stem : $0.name, isFolder: $0.isFolder) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// "Letter.docx" -> ("Letter", "docx"). A plain folder's dots are part of its name ("v1.2 kit").
    static func parts(_ name: String, isFolder: Bool) -> (stem: String, ext: String) {
        let ns = name as NSString
        let ext = ns.pathExtension
        guard !ext.isEmpty, !ns.deletingPathExtension.isEmpty, !isFolder || ["pages", "numbers", "key", "rtfd"].contains(ext.lowercased()) else {
            return (name, "")
        }
        return (ns.deletingPathExtension, ext)
    }

    /// Why a typed name can't be a new file's, nil when it can. macOS allows all but "/" and NUL.
    public static func nameProblem(_ name: String) -> String? {
        if name.isEmpty || name == "." || name == ".." { return "Type a name for the file" }
        if name.contains("/") || name.contains("\0") { return "A file name can't have a “/”" }
        if name.utf8.count > 255 { return "That name is too long" }
        return nil
    }

    /// What a new, blank file of this extension holds. An empty .rtf isn't a valid document; the rest start empty.
    public static func blankContents(ext: String) -> Data {
        ext.lowercased() == "rtf" ? Data("{\\rtf1}".utf8) : Data()
    }
}

extension FileOps {
    /// A copy of the template at `path` in `folder`, under its own name or the next free one, dated now.
    public static func newFromTemplate(_ path: String, in folder: String, work: StepWork? = nil) throws -> String {
        let name = uniqueName((path as NSString).lastPathComponent, in: folder)
        return try copyTemplate(path, name: name, in: folder, work: work)
    }

    static func copyTemplate(_ path: String, name: String, in folder: String, work: StepWork? = nil) throws -> String {
        let dest = (folder as NSString).appendingPathComponent(name)
        // A link in the templates folder stands for what it points to.
        let source = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        do {
            if let work { try work.copy(source.path, to: dest) } else { try FileManager.default.copyItem(at: source, to: URL(fileURLWithPath: dest)) }
        } catch OperationError.cancelled {
            throw OperationError.cancelled
        } catch {
            throw OperationError.failed(name, error.localizedDescription)
        }
        // A new file is new: not as old as its template, and never locked by it.
        let now = Date()
        try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: dest)
        try? FileManager.default.setAttributes([.creationDate: now, .modificationDate: now], ofItemAtPath: dest)
        return dest
    }
}
