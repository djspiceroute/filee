import AppKit
import FileeCore

/// The listing of 1 folder shown inside a view: a row opened in place in the list, a deeper column (bug 58). It runs in the
/// background, as opening a folder does (`FolderModel.load`): the window waits a moment for it, so an ordinary folder shows at
/// once and whole, and answers while a slow drive goes on. Used on the main thread only.
final class SubfolderLoad {
    struct Result {
        var items: [FileItem] = []
        /// The folder isn't there anymore.
        var gone = false
    }

    private final class Box: @unchecked Sendable {
        /// Written before the main thread is told, and read only there.
        var result = Result()
    }

    /// The listing took longer than the window waits: its grey rows show until `later` runs.
    private(set) var isLoading = false
    /// It changed on disk meanwhile: listed once more when this one is done.
    private var again = false

    /// How many are late now. While a drive thinks, the next folders on it hold the window hardly at all.
    private static var late = 0
    private static let queue = DispatchQueue(label: "filee.subfolders", qos: .userInitiated, attributes: .concurrent)

    /// The folder's items when they come in time. Else nil, and `later` gets them on the main thread.
    func list(_ folder: String, later: @escaping (Result) -> Void) -> Result? {
        if isLoading {
            again = true
            return nil
        }
        let box = Box()
        let slow = FolderModel.qaSlow.isEmpty ? nil : FolderModel.qaSlow[canonicalFolder(folder)]
        let work = DispatchWorkItem {
            do {
                let items = try DirectoryLister.list(folder)
                if let slow { Thread.sleep(forTimeInterval: slow.delay * (Double(items.count) / Double(max(1, slow.batch))).rounded(.up)) }
                box.result.items = items
            } catch {
                var isDir: ObjCBool = false
                box.result.gone = !FileManager.default.fileExists(atPath: folder, isDirectory: &isDir) || !isDir.boolValue
            }
        }
        Self.queue.async(execute: work)
        let hold = Self.late > 0 ? 0.02 : SlowFolder.hold(network: NetworkFolders.contains(folder))
        if work.wait(timeout: .now() + hold) == .success { return box.result }
        isLoading = true
        Self.late += 1
        work.notify(queue: .main) {
            Self.late -= 1
            self.isLoading = false
            let repeats = self.again
            self.again = false
            later(box.result)
            if repeats, let newer = self.list(folder, later: later) { later(newer) }
        }
        return nil
    }
}
