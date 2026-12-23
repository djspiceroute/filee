import Foundation

/// A name that doesn't fit the room it has (under a thumbnail): "…" in the middle, its start and its whole extension kept.
public enum NameCut {
    /// An "extension" longer than this is part of the name ("1. My long title").
    static let longestExtension = 12

    /// The name as it is if it `fits`, else as much of it as does: the start, "…", some of the end (1 letter in 3) and the
    /// extension with its dot. `keepsExtension` is off for folders. Too narrow for any of it: "…" and the extension.
    public static func middle(_ name: String, keepsExtension: Bool = true, fits: (String) -> Bool) -> String {
        if name.isEmpty || fits(name) { return name }
        let letters = Array(name)
        var ext = 0
        if keepsExtension, let dot = letters.lastIndex(of: "."), dot > 0, letters.count - dot - 1 <= longestExtension { ext = letters.count - dot }
        func cut(_ kept: Int) -> String {
            let end = kept / 3
            return String(letters[..<(kept - end)]) + "…" + String(letters[(letters.count - ext - end)...])
        }
        var least = 0, most = max(0, letters.count - ext - 1)
        while least < most {
            let kept = (least + most + 1) / 2
            if fits(cut(kept)) { least = kept } else { most = kept - 1 }
        }
        return cut(least)
    }
}
