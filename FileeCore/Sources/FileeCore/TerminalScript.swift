import Foundation

/// The small script a terminal action runs: its name, the commands, then a wait for Return.
public enum TerminalScript {
    public static func text(name: String, calls: [[String]]) -> String {
        """
        #!/bin/zsh
        unset PYTHONPATH
        print -r -- \(quote("▶ " + name))
        \(calls.map { $0.map(quote).joined(separator: " ") }.joined(separator: "\n"))
        echo
        echo "✅ Done. Press Return to close."
        read
        """
    }

    /// `s` as 1 word the shell doesn't read anything into: `$( )`, backticks and spaces stay text.
    public static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
