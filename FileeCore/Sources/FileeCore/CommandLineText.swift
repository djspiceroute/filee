import Foundation

public enum CommandLineError: Error, LocalizedError, Equatable, Sendable {
    case unclosedQuote

    public var errorDescription: String? {
        switch self {
        case .unclosedQuote:
            return "A quote isn't closed"
        }
    }
}

/// Converts a command's argument array to a single line of text and back without shell expansion.
public enum CommandLineText {
    /// Joins arguments with spaces, quoting any argument that is empty or contains spaces, quotes or backslashes.
    public static func text(from arguments: [String]) -> String {
        arguments.map(quote).joined(separator: " ")
    }

    private static func quote(_ arg: String) -> String {
        if arg.isEmpty { return "''" }
        let needsQuoting = arg.unicodeScalars.contains { scalar in
            CharacterSet.whitespacesAndNewlines.contains(scalar)
                || scalar == "'"
                || scalar == "\""
                || scalar == "\\"
        }
        guard needsQuoting else { return arg }
        // Single quotes keep every character literal except `'`.
        if !arg.unicodeScalars.contains("'") {
            return "'\(arg)'"
        }
        var out = "\""
        for scalar in arg.unicodeScalars {
            if scalar == "\\" || scalar == "\"" {
                out.append("\\")
            }
            out.unicodeScalars.append(scalar)
        }
        out.append("\"")
        return out
    }

    /// Splits a single line of text into arguments. Spaces separate; `'...'` and `"..."` group; backslash
    /// escapes outside quotes and before `"` or `\` inside double quotes. Nothing is expanded.
    public static func split(_ text: String) throws -> [String] {
        enum Quote { case none, single, double }
        let scalars = Array(text.unicodeScalars)
        var args: [String] = []
        var current = String.UnicodeScalarView()
        var inToken = false
        var quote = Quote.none
        var i = 0

        while i < scalars.count {
            let c = scalars[i]
            switch quote {
            case .none:
                if CharacterSet.whitespacesAndNewlines.contains(c) {
                    if inToken {
                        args.append(String(current))
                        current = String.UnicodeScalarView()
                        inToken = false
                    }
                    i += 1
                } else if c == "'" {
                    quote = .single
                    inToken = true
                    i += 1
                } else if c == "\"" {
                    quote = .double
                    inToken = true
                    i += 1
                } else if c == "\\" {
                    inToken = true
                    if i + 1 < scalars.count {
                        current.append(scalars[i + 1])
                        i += 2
                    } else {
                        current.append(c)
                        i += 1
                    }
                } else {
                    inToken = true
                    current.append(c)
                    i += 1
                }
            case .single:
                if c == "'" {
                    quote = .none
                } else {
                    current.append(c)
                }
                i += 1
            case .double:
                if c == "\"" {
                    quote = .none
                    i += 1
                } else if c == "\\", i + 1 < scalars.count {
                    let next = scalars[i + 1]
                    if next == "\"" || next == "\\" {
                        current.append(next)
                    } else {
                        current.append(c)
                        current.append(next)
                    }
                    i += 2
                } else {
                    current.append(c)
                    i += 1
                }
            }
        }

        if quote != .none {
            throw CommandLineError.unclosedQuote
        }
        if inToken {
            args.append(String(current))
        }
        return args
    }
}
