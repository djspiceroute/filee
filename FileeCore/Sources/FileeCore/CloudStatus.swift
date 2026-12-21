import Foundation

/// The sync state of 1 item in a cloud folder (SPEC 3, Cloud status): iCloud Drive and every File Provider cloud
/// (Dropbox, Google Drive, OneDrive, Proton Drive, Box…). One code path for all of them: the public ubiquitous URL
/// resource keys, which every provider answers (R7 spike, 21st December 2026). Provider-only decorations (OneDrive's
/// Shared, Finder Sync badges) can't be read by other apps and aren't promised.
public struct CloudStatus: Equatable, Sendable {
    /// What the row shows, most urgent first: only 1 badge per row.
    public enum Badge: String, CaseIterable, Sendable {
        case error, conflict, downloading, uploading, cloudOnly, shared

        /// The icon's name (icons.json, SF Symbols' names).
        public var symbol: String {
            switch self {
            case .error: return "exclamationmark.icloud"
            case .conflict: return "exclamationmark.triangle"
            case .downloading: return "icloud.and.arrow.down"
            case .uploading: return "icloud.and.arrow.up"
            case .cloudOnly: return "icloud"
            case .shared: return "person.2"
            }
        }

        /// The tooltip and the VoiceOver label.
        public var title: String {
            switch self {
            case .error: return "Sync error"
            case .conflict: return "Sync conflict: 2 versions to choose from"
            case .downloading: return "Downloading"
            case .uploading: return "Uploading"
            case .cloudOnly: return "In the cloud only: opening it downloads it"
            case .shared: return "Shared"
            }
        }
    }

    /// In iCloud Drive or a File Provider folder.
    public var isCloud: Bool
    /// The contents aren't on this Mac (download status "not downloaded", or SF_DATALESS).
    public var isCloudOnly: Bool
    /// The latest version is on this Mac (download status "current").
    public var isCurrent: Bool
    public var isDownloading: Bool
    public var isUploading: Bool
    /// Every change has reached the cloud.
    public var isUploaded: Bool
    public var hasConflict: Bool
    public var hasError: Bool
    public var isShared: Bool

    public init(isCloud: Bool = true, isCloudOnly: Bool = false, isCurrent: Bool = false, isDownloading: Bool = false,
                isUploading: Bool = false, isUploaded: Bool = false, hasConflict: Bool = false, hasError: Bool = false,
                isShared: Bool = false) {
        self.isCloud = isCloud
        self.isCloudOnly = isCloudOnly
        self.isCurrent = isCurrent
        self.isDownloading = isDownloading
        self.isUploading = isUploading
        self.isUploaded = isUploaded
        self.hasConflict = hasConflict
        self.hasError = hasError
        self.isShared = isShared
    }

    /// Not a cloud item: no badge, no Download commands.
    public static let local = CloudStatus(isCloud: false)

    /// The badge, most urgent first. A fully downloaded and uploaded file shows none: quiet is the normal state.
    public var badge: Badge? {
        guard isCloud else { return nil }
        if hasError { return .error }
        if hasConflict { return .conflict }
        if isDownloading { return .downloading }
        if isUploading { return .uploading }
        if isCloudOnly { return .cloudOnly }
        if isShared { return .shared }
        return nil
    }

    /// Download Now has something to do: the contents are in the cloud only (or older than the cloud's).
    public var canDownload: Bool { isCloud && !isDownloading && (isCloudOnly || !isCurrent) }

    /// Remove Download is safe: a local copy exists and every change is in the cloud (nothing uploading, no conflict,
    /// no error), so freeing it loses nothing. It never deletes the file: macOS evicts the local copy only.
    public var canRemoveDownload: Bool { isCloud && !isCloudOnly && isUploaded && !isUploading && !hasConflict && !hasError }

    /// A state that changes on its own (a download or upload running): read again while it shows.
    public var isTransient: Bool { isDownloading || isUploading }

    /// The keys `read` asks for: 1 call per item (about 1.7 ms each on DJ's Mac, so on-screen rows only).
    public static let keys: Set<URLResourceKey> = [
        .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsDownloadingKey,
        .ubiquitousItemIsUploadingKey, .ubiquitousItemIsUploadedKey, .ubiquitousItemHasUnresolvedConflictsKey,
        .ubiquitousItemDownloadingErrorKey, .ubiquitousItemUploadingErrorKey, .ubiquitousItemIsSharedKey,
    ]

    /// The status from the resource values (nil values count as false). Not ubiquitous: `local`.
    public static func from(isUbiquitous: Bool?, downloadingStatus: URLUbiquitousItemDownloadingStatus?, isDownloading: Bool?,
                            isUploading: Bool?, isUploaded: Bool?, hasConflicts: Bool?, downloadError: Bool,
                            uploadError: Bool, isShared: Bool?, isDataless: Bool = false) -> CloudStatus {
        guard isUbiquitous == true else { return .local }
        let notDownloaded = downloadingStatus == .notDownloaded || (downloadingStatus == nil && isDataless)
        return CloudStatus(
            isCloud: true,
            isCloudOnly: notDownloaded,
            isCurrent: downloadingStatus == .current,
            isDownloading: isDownloading == true,
            isUploading: isUploading == true,
            isUploaded: isUploaded == true,
            hasConflict: hasConflicts == true,
            hasError: downloadError || uploadError,
            isShared: isShared == true)
    }

    /// Reads 1 item's status from macOS. A read that fails: nil (the caller keeps what the listing said).
    public static func read(_ url: URL, isDataless: Bool = false) -> CloudStatus? {
        guard let v = try? url.resourceValues(forKeys: keys) else { return nil }
        return from(isUbiquitous: v.isUbiquitousItem, downloadingStatus: v.ubiquitousItemDownloadingStatus,
                    isDownloading: v.ubiquitousItemIsDownloading, isUploading: v.ubiquitousItemIsUploading,
                    isUploaded: v.ubiquitousItemIsUploaded, hasConflicts: v.ubiquitousItemHasUnresolvedConflicts,
                    downloadError: v.ubiquitousItemDownloadingError != nil, uploadError: v.ubiquitousItemUploadingError != nil,
                    isShared: v.ubiquitousItemIsShared, isDataless: isDataless)
    }

    /// The status a listing alone gives (no system call): cloud-only when SF_DATALESS is set, else unknown (nil).
    public static func fromListing(_ item: FileItem) -> CloudStatus? {
        item.isDataless ? CloudStatus(isCloudOnly: true, isUploaded: true) : nil
    }
}

/// Which folders hold cloud items, so the full status is read only there: every other folder costs nothing.
public enum CloudFolders {
    /// The roots, resolved (realpath): ~/Library/CloudStorage and ~/Library/Mobile Documents (iCloud Drive and the
    /// apps' iCloud folders). ~/Dropbox is a symlink into CloudStorage now, so a canonical path finds it.
    public static func roots(home: String = NSHomeDirectory()) -> [String] {
        ["Library/CloudStorage", "Library/Mobile Documents"].map {
            canonicalPath((home as NSString).appendingPathComponent($0))
        }
    }

    /// The folder (canonical, as `canonicalPath` gives it) is a cloud root or inside one.
    public static func contains(_ canonicalFolder: String, roots: [String]) -> Bool {
        roots.contains { canonicalFolder == $0 || canonicalFolder.hasPrefix($0 + "/") }
    }

    /// What a cloud command does with a selection: the items it acts on and how many it leaves alone.
    public struct Plan: Equatable, Sendable {
        public var paths: [String]
        public var skipped: Int
    }

    /// Download Now acts on the items that aren't downloaded; Remove Download on the safe ones only (`canRemoveDownload`).
    public static func plan(_ items: [(path: String, status: CloudStatus)], removeDownload: Bool) -> Plan {
        let cloud = items.filter { $0.status.isCloud }
        let acting = cloud.filter { removeDownload ? $0.status.canRemoveDownload : $0.status.canDownload }
        return Plan(paths: acting.map(\.path), skipped: cloud.count - acting.count)
    }
}
