import Foundation

/// Rewrites content that reads badly aloud — LaTeX/Unicode math, fenced code
/// blocks, and markdown tables — into something a listener can follow. Runs in
/// `TextPreprocessor` before markdown stripping (which would otherwise mangle
/// the table pipes and code fences).
enum SpokenFormatter {
    static func apply(_ text: String) -> String {
        var s = text
        s = replaceCodeBlocks(in: s)
        s = replaceTables(in: s)
        s = replaceMath(in: s)
        s = replaceMathSymbols(in: s)
        return s
    }

    // MARK: Code blocks

    /// ```lang … ``` → "Code block in Lang, N lines, skipped."
    static func replaceCodeBlocks(in text: String) -> String {
        guard let re = try? NSRegularExpression(pattern: "```[ \\t]*([A-Za-z0-9_+#.-]*)[^\\n]*\\n([\\s\\S]*?)```") else {
            return text
        }
        let ns = text as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let lang = ns.substring(with: m.range(at: 1))
            let body = ns.substring(with: m.range(at: 2))
            let lines = body.split(separator: "\n", omittingEmptySubsequences: true).count
            out += codeSummary(language: lang, lines: lines)
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    static func codeSummary(language: String, lines: Int) -> String {
        let names = ["js": "JavaScript", "ts": "TypeScript", "py": "Python", "rb": "Ruby",
                     "sh": "shell", "bash": "shell", "zsh": "shell", "objc": "Objective-C",
                     "cpp": "C++", "c++": "C++", "cs": "C#", "kt": "Kotlin", "rs": "Rust",
                     "md": "Markdown", "yml": "YAML", "json": "JSON", "sql": "SQL",
                     "html": "HTML", "css": "CSS", "swift": "Swift", "go": "Go"]
        let key = language.lowercased()
        let name = names[key] ?? (language.isEmpty ? "" : language.prefix(1).uppercased() + language.dropFirst())
        let lineWord = lines == 1 ? "line" : "lines"
        let lang = name.isEmpty ? "" : " in \(name)"
        return "\n(Code block\(lang), \(lines) \(lineWord), skipped.)\n"
    }

    // MARK: Tables

    /// Markdown tables → "Table with 2 rows and 3 columns. Row 1: Name: Ada, …"
    static func replaceTables(in text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        var i = 0
        while i + 1 < lines.count {
            guard isTableRow(lines[i]), isSeparator(lines[i + 1]) else { i += 1; continue }
            let header = cells(lines[i])
            var j = i + 2
            var rows: [[String]] = []
            while j < lines.count, isTableRow(lines[j]) {
                rows.append(cells(lines[j]))
                j += 1
            }
            let spoken = speakTable(header: header, rows: rows)
            lines.replaceSubrange(i..<j, with: [spoken])
            i += 1
        }
        return lines.joined(separator: "\n")
    }

    static func speakTable(header: [String], rows: [[String]], maxRows: Int = 20) -> String {
        let rowWord = rows.count == 1 ? "row" : "rows"
        let colWord = header.count == 1 ? "column" : "columns"
        var parts = ["Table with \(rows.count) \(rowWord) and \(header.count) \(colWord)."]
        for (n, row) in rows.prefix(maxRows).enumerated() {
            let fields = row.enumerated().compactMap { idx, value -> String? in
                let v = value.trimmingCharacters(in: .whitespaces)
                guard !v.isEmpty else { return nil }
                let h = idx < header.count ? header[idx] : ""
                return h.isEmpty ? v : "\(h): \(v)"
            }
            parts.append("Row \(n + 1): \(fields.joined(separator: ", ")).")
        }
        if rows.count > maxRows {
            parts.append("And \(rows.count - maxRows) more rows.")
        }
        return parts.joined(separator: " ")
    }

    private static func isTableRow(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.contains("|") && t.filter({ $0 == "|" }).count >= 1 && !isSeparator(line)
            && (t.hasPrefix("|") || t.hasSuffix("|") || t.filter({ $0 == "|" }).count >= 2)
    }

    private static func isSeparator(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.contains("-"), t.contains("|") || t.hasPrefix(":") || t.hasPrefix("-") else { return false }
        return t.allSatisfy { "|-: \t".contains($0) } && t.filter({ $0 == "-" }).count >= 3
    }

    private static func cells(_ line: String) -> [String] {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") { t.removeLast() }
        return t.components(separatedBy: "|").map {
            $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "**", with: "")
        }
    }

    // MARK: Math

    /// Finds LaTeX math ($$…$$, \[…\], \(…\), $…$) and speaks it.
    static func replaceMath(in text: String) -> String {
        var s = text
        s = replace(#"\$\$([\s\S]+?)\$\$"#, in: s) { " " + speakLatex($0) + ". " }
        s = replace(#"\\\[([\s\S]+?)\\\]"#, in: s) { " " + speakLatex($0) + ". " }
        s = replace(#"\\\(([\s\S]+?)\\\)"#, in: s) { speakLatex($0) }
        // Inline $…$ — only when it really looks like math, so "$5 and $10"
        // (currency) is left alone.
        s = replace(#"(?<![\\$\w])\$([^$\n]{1,200}?)\$(?![\w$])"#, in: s) { inner in
            looksLikeMath(inner) ? speakLatex(inner) : "$" + inner + "$"
        }
        return s
    }

    static func looksLikeMath(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.count == 1, t.first?.isLetter == true { return true }        // $x$
        if t.first == " " || t.last == " " { return false }
        if t.contains(where: { "\\^_{}=<>".contains($0) }) { return true }
        return t.range(of: #"^[A-Za-z]\s*[+\-*/]\s*[A-Za-z0-9]"#, options: .regularExpression) != nil
    }

    private static func replace(_ pattern: String, in text: String,
                                _ transform: (String) -> String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += transform(ns.substring(with: m.range(at: 1)))
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    /// Unicode math that often appears in PDFs (and that many voices skip or
    /// read as "question mark").
    static func replaceMathSymbols(in text: String) -> String {
        let map: [(String, String)] = [
            ("≤", " less than or equal to "), ("≥", " greater than or equal to "),
            ("≠", " not equal to "), ("≈", " approximately "), ("±", " plus or minus "),
            ("×", " times "), ("÷", " divided by "), ("∞", " infinity "), ("→", " to "),
            ("⇒", " implies "), ("∑", " the sum of "), ("∏", " the product of "),
            ("∫", " the integral of "), ("∂", " partial "), ("∇", " nabla "), ("∈", " in "),
            ("∉", " not in "), ("⊂", " subset of "), ("∪", " union "), ("∩", " intersection "),
            ("∀", " for all "), ("∃", " there exists "), ("√", " the square root of "),
            ("²", " squared "), ("³", " cubed ")
        ]
        var s = text
        for (symbol, word) in map where s.contains(symbol) {
            s = s.replacingOccurrences(of: symbol, with: word)
        }
        return s
    }

    // MARK: LaTeX → speech

    static func speakLatex(_ source: String) -> String {
        var parser = LatexSpeaker(Array(source))
        let words = parser.parseSequence(until: nil)
        return words.joined(separator: " ")
            .replacingOccurrences(of: " ,", with: ",")
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespaces)
    }
}

/// A tiny recursive-descent reader for common LaTeX math.
private struct LatexSpeaker {
    let chars: [Character]
    var i = 0

    init(_ chars: [Character]) { self.chars = chars }

    static let commands: [String: String] = [
        "alpha": "alpha", "beta": "beta", "gamma": "gamma", "delta": "delta",
        "epsilon": "epsilon", "varepsilon": "epsilon", "zeta": "zeta", "eta": "eta",
        "theta": "theta", "vartheta": "theta", "iota": "iota", "kappa": "kappa",
        "lambda": "lambda", "mu": "mu", "nu": "nu", "xi": "xi", "pi": "pi",
        "rho": "rho", "sigma": "sigma", "tau": "tau", "upsilon": "upsilon",
        "phi": "phi", "varphi": "phi", "chi": "chi", "psi": "psi", "omega": "omega",
        "Gamma": "capital gamma", "Delta": "capital delta", "Theta": "capital theta",
        "Lambda": "capital lambda", "Sigma": "capital sigma", "Pi": "capital pi",
        "Phi": "capital phi", "Psi": "capital psi", "Omega": "capital omega",
        "cdot": "times", "times": "times", "div": "divided by", "pm": "plus or minus",
        "mp": "minus or plus", "leq": "is less than or equal to", "le": "is less than or equal to",
        "geq": "is greater than or equal to", "ge": "is greater than or equal to",
        "neq": "is not equal to", "ne": "is not equal to", "approx": "is approximately",
        "equiv": "is equivalent to", "sim": "is similar to", "propto": "is proportional to",
        "infty": "infinity", "to": "goes to", "rightarrow": "goes to", "leftarrow": "from",
        "Rightarrow": "implies", "implies": "implies", "iff": "if and only if",
        "in": "in", "notin": "not in", "subset": "subset of", "subseteq": "subset of",
        "cup": "union", "cap": "intersection", "forall": "for all", "exists": "there exists",
        "partial": "partial", "nabla": "nabla", "prime": "prime", "emptyset": "the empty set",
        "ldots": "and so on", "cdots": "and so on", "dots": "and so on",
        "log": "log", "ln": "natural log", "exp": "exp", "sin": "sine", "cos": "cosine",
        "tan": "tangent", "max": "max", "min": "min", "arg": "arg", "det": "determinant",
        "mid": "given", "neg": "not", "land": "and", "lor": "or", "circ": "composed with",
        "langle": "", "rangle": "", "left": "", "right": "", "big": "", "Big": "",
        "quad": "", "qquad": "", "displaystyle": "", "limits": "", "nolimits": ""
    ]

    mutating func parseSequence(until terminator: Character?) -> [String] {
        var out: [String] = []
        while i < chars.count {
            let c = chars[i]
            if let terminator, c == terminator { i += 1; break }
            out += parseAtomWithScripts()
        }
        return out.filter { !$0.isEmpty }
    }

    /// An atom followed by any ^ / _ scripts.
    mutating func parseAtomWithScripts() -> [String] {
        var base = parseAtom()
        // Big operators read their limits as "from … to … of".
        let isBigOp = base.first.map { ["the sum", "the product", "the integral", "the limit"].contains($0) } ?? false
        var lower: [String]?
        var upper: [String]?
        while i < chars.count, chars[i] == "^" || chars[i] == "_" {
            let op = chars[i]
            i += 1
            let arg = parseArgument()
            if op == "_" { lower = arg } else { upper = arg }
            if !isBigOp {
                if op == "_" {
                    base += ["sub"] + arg
                } else {
                    base += power(arg)
                }
            }
        }
        if isBigOp, lower != nil || upper != nil {
            if base == ["the limit"], let lower { return base + ["as"] + lower + ["of"] }
            if let lower { base += ["from"] + lower }
            if let upper { base += ["to"] + upper }
            base += ["of"]
        }
        return base
    }

    func power(_ arg: [String]) -> [String] {
        switch arg {
        case ["2"]: return ["squared"]
        case ["3"]: return ["cubed"]
        case ["T"]: return ["transpose"]
        case ["minus", "1"]: return ["inverse"]
        case ["prime"]: return ["prime"]
        default: return ["to the power of"] + arg + (arg.count > 1 ? [","] : [])
        }
    }

    /// A braced group or a single atom (for script / command arguments).
    mutating func parseArgument() -> [String] {
        skipSpaces()
        guard i < chars.count else { return [] }
        if chars[i] == "{" {
            i += 1
            return parseSequence(until: "}")
        }
        return parseAtom()
    }

    mutating func parseAtom() -> [String] {
        skipSpaces()
        guard i < chars.count else { return [] }
        let c = chars[i]
        switch c {
        case "{":
            i += 1
            return parseSequence(until: "}")
        case "\\":
            return parseCommand()
        case "=": i += 1; return ["equals"]
        case "+": i += 1; return ["plus"]
        case "-": i += 1; return ["minus"]
        case "*": i += 1; return ["times"]
        case "/": i += 1; return ["over"]
        case "<": i += 1; return ["is less than"]
        case ">": i += 1; return ["is greater than"]
        case "!": i += 1; return ["factorial"]
        case ",": i += 1; return [","]
        case "'": i += 1; return ["prime"]
        case "(", ")", "[", "]", "|", "&", "~", ";", ":", "}":
            i += 1; return []
        default:
            if c.isNumber {
                var num = ""
                while i < chars.count, chars[i].isNumber || chars[i] == "." { num.append(chars[i]); i += 1 }
                return [num]
            }
            i += 1
            return [String(c)]
        }
    }

    mutating func parseCommand() -> [String] {
        i += 1   // backslash
        guard i < chars.count else { return [] }
        var name = ""
        while i < chars.count, chars[i].isLetter { name.append(chars[i]); i += 1 }
        if name.isEmpty {
            // Escaped symbol: \, \; \{ \% …
            let c = chars[i]; i += 1
            return c == "{" || c == "}" || c == "%" || c == "$" || c == "#" ? [String(c)] : []
        }
        switch name {
        case "frac", "dfrac", "tfrac":
            let num = parseArgument(), den = parseArgument()
            if num.count <= 1 && den.count <= 1 { return num + ["over"] + den }
            return ["the fraction"] + num + ["over"] + den + [","]
        case "sqrt":
            skipSpaces()
            if i < chars.count, chars[i] == "[" {
                i += 1
                let n = parseSequence(until: "]")
                return ["the"] + n + ["th root of"] + parseArgument()
            }
            let arg = parseArgument()
            return ["the square root of"] + arg + (arg.count > 1 ? [","] : [])
        case "sum": return ["the sum"]
        case "prod": return ["the product"]
        case "int", "iint", "oint": return ["the integral"]
        case "lim": return ["the limit"]
        case "text", "textrm", "textit", "mathrm", "mathbf", "mathit", "mathcal",
             "mathbb", "boldsymbol", "operatorname", "mathsf", "mathtt":
            return parseArgument()
        case "hat": return parseArgument() + ["hat"]
        case "bar", "overline": return parseArgument() + ["bar"]
        case "tilde": return parseArgument() + ["tilde"]
        case "vec": return ["vector"] + parseArgument()
        case "dot": return parseArgument() + ["dot"]
        case "ddot": return parseArgument() + ["double dot"]
        case "begin", "end":
            _ = parseArgument()   // environment name
            return []
        default:
            if let word = Self.commands[name] { return word.isEmpty ? [] : [word] }
            return [name]
        }
    }

    mutating func skipSpaces() {
        while i < chars.count, chars[i].isWhitespace { i += 1 }
    }
}
