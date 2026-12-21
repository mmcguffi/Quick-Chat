import AppKit

/// Finds the parts of a code block worth coloring. It knows families of languages rather than full
/// grammars, which is enough for the short snippets in a chat.
enum CodeColors {
    private enum Family: Hashable { case slashes, css, json, hashes, shell, yaml, dashes, markup, diff }

    private static let families: [Family: [String]] = [
        .slashes: ["c", "c++", "cpp", "cc", "h", "hpp", "cs", "csharp", "dart", "go", "golang", "groovy", "java",
                   "javascript", "js", "jsx", "mjs", "cjs", "kotlin", "kt", "objc", "objective-c", "php", "rust", "rs",
                   "scala", "swift", "ts", "tsx", "typescript", "zig"],
        .css: ["css", "scss", "less"],
        .json: ["json", "json5", "jsonc"],
        .hashes: ["elixir", "ex", "julia", "jl", "nix", "perl", "pl", "python", "py", "r", "ruby", "rb"],
        .shell: ["bash", "console", "dockerfile", "fish", "make", "makefile", "powershell", "ps1", "pwsh", "sh",
                 "shell", "zsh"],
        .yaml: ["conf", "env", "gitignore", "ini", "toml", "yaml", "yml"],
        .dashes: ["haskell", "hs", "lua", "sql"],
        .markup: ["html", "svg", "vue", "xml"],
        .diff: ["diff", "patch"],
    ]

    private static let keywords = """
        abstract and any as assert async await begin bool boolean break byte case catch char class const constexpr \
        continue crate def default defer del delete do done double elif else elsif end enum esac except export extends \
        extension extern false fi final finally float fn for from func function global go guard if impl implements \
        import in init inout instanceof int interface internal is lambda let local long loop match mod module mut \
        namespace new nil none None not null of or override package pass private protected protocol pub public raise \
        range readonly ref require return self Self short static string struct super switch synchronized template then \
        this throw throws trait true True False try type typealias typedef typeof undefined union unless unsafe until \
        use using val var virtual void when where while with yield
        """
    private static let queries = """
        add all alter and as asc between by case create delete desc distinct drop else end exists from full group \
        having in index inner insert into is join key left like limit not null offset on or order outer primary right \
        select set table then union unique update values view when where with function local return if for while do \
        repeat until elseif true false nil
        """

    private static let comment = NSColor(white: 0.60, alpha: 1)
    private static let string = NSColor(red: 0.62, green: 0.84, blue: 0.56, alpha: 1)
    private static let number = NSColor(red: 0.46, green: 0.82, blue: 0.90, alpha: 1)
    private static let keyword = NSColor(red: 1.00, green: 0.53, blue: 0.64, alpha: 1)
    private static let call = NSColor(red: 0.62, green: 0.74, blue: 1.00, alpha: 1)
    private static let name = NSColor(red: 0.96, green: 0.76, blue: 0.48, alpha: 1)

    /// The patterns of a family in order of priority, each with the color of what it matches.
    private static func rules(_ family: Family) -> [(pattern: String, color: NSColor)] {
        // A string may still be missing its end while a reply is arriving.
        let quoted = #""(?:\\.|[^"\\\n])*(?:"|\z)|'(?:\\.|[^'\\\n])*'"#
        let digits = #"\b(?:0[xX][\da-fA-F_]+|\d[\d_]*(?:\.\d+)?(?:[eE][+-]?\d+)?)\b"#
        func words(_ list: String) -> String {
            #"\b(?:"# + list.split(separator: " ").joined(separator: "|") + #")\b"#
        }
        let code = [(digits, number), (words(keywords), keyword), (#"\b[A-Za-z_]\w*(?=\()"#, call), (#"\b[A-Z]\w*\b"#, name)]
        switch family {
        case .slashes:
            return [(#"//[^\n]*|/\*[\s\S]*?(?:\*/|\z)"#, comment), (quoted + #"|`(?:\\.|[^`\\])*(?:`|\z)"#, string)] + code
        case .css:
            return [(#"/\*[\s\S]*?(?:\*/|\z)"#, comment), (quoted, string), (#"#[\da-fA-F]{3,8}\b|-?\b\d+(?:\.\d+)?(?:[a-z]+|%)?"#, number),
                    (#"[\w-]+(?=\s*:[^:])|--[\w-]+"#, call), (#"[.#@&][\w-]+"#, name)]
        case .json:
            return [(#"//[^\n]*"#, comment), (#""(?:\\.|[^"\\\n])*"(?=\s*:)"#, call), (quoted, string), (digits, number),
                    (words("true false null"), keyword)]
        case .hashes:
            return [(#"#[^\n]*"#, comment), (#""""[\s\S]*?(?:"""|\z)|'''[\s\S]*?(?:'''|\z)|"# + quoted, string)] + code
        case .shell:
            return [(#"(?<![^\s;])#[^\n]*"#, comment), (quoted, string), (#"\$\{?\w+\}?"#, name), (#"(?<=\s)--?[A-Za-z][\w-]*"#, number),
                    (words(keywords), keyword), (#"(?m)(?:^|(?<=[|;&]\s))[ \t]*(?:\$ )?[A-Za-z][\w./-]*"#, call)]
        case .yaml:
            return [(#"(?<![^\s])[#;][^\n]*"#, comment), (#"(?m)^[ \t-]*[\w.-]+(?=\s*[:=])|(?m)^\[[^\]\n]*\]"#, call), (quoted, string),
                    (digits, number), (words("true false null yes no on off"), keyword)]
        case .dashes:
            return [(#"--[^\n]*|/\*[\s\S]*?(?:\*/|\z)"#, comment), (quoted, string), (digits, number), ("(?i)" + words(queries), keyword),
                    (#"\b[A-Za-z_]\w*(?=\()"#, call)]
        case .markup:
            return [(#"<!--[\s\S]*?(?:-->|\z)"#, comment), (#"</?[A-Za-z][\w:-]*|/?>"#, keyword), (#"\b[\w:@-]+(?==)"#, call),
                    (#"(?<==)(?:"[^"]*"|'[^']*')"#, string)]
        case .diff:
            return [(#"(?m)^@@[^\n]*"#, call), (#"(?m)^(?:\+\+\+|---)[^\n]*"#, comment), (#"(?m)^\+[^\n]*"#, string), (#"(?m)^-[^\n]*"#, keyword)]
        }
    }

    @MainActor private static var patterns: [Family: (NSRegularExpression, [NSColor])] = [:]

    /// Signs of a family in code that doesn't name its language, the surest first. Anything unclear stays plain.
    private static let signs: [(Family, NSRegularExpression)] = [
        (.diff, #"(?m)^@@ .+ @@|^diff --git "#),
        (.json, #"\A\s*(?:\{\s*"[^"\n]*"\s*:|\[\s*[\[{])"#),
        (.markup, #"\A\s*<[!?A-Za-z][^>\n]*>"#),
        (.shell, #"\A\s*(?:#!.*sh\b|\$ \w|(?:sudo|git|npm|npx|pnpm|yarn|brew|pip3?|cd|curl|docker|ssh|chmod|mkdir) [\w./~-])"#),
        (.dashes, #"(?i)\A\s*(?:select\b[^;]+\bfrom|insert\s+into|update\s+\w+\s+set|create\s+table|delete\s+from)\b"#),
        (.slashes, #"(?m)[;{][ \t]*$|^\s*//|^\s*(?:let|const|var)\s+\w[^\n]*=|\b(?:func|function|fn)\s+\w+\s*[(<]|\)\s*=>"#),
        (.hashes, #"(?m)^\s*(?:def\s+\w+\s*\(|class\s+\w+(?:\([^)\n]*\))?:|from\s+[\w.]+\s+import\s|import\s+[\w.]+(?:\s+as\s+\w+)?[ \t]*$)|^\s*print\("#),
    ].map { ($0, try! NSRegularExpression(pattern: $1)) }

    private static func family(of code: String, language: String?) -> Family? {
        if let language = language?.lowercased() { return families.first { $0.value.contains(language) }?.key }
        let all = NSRange(location: 0, length: code.utf16.count)
        return signs.first { $0.1.firstMatch(in: code, range: all) != nil }?.0
    }

    /// Each part's place in the code and its color. Text and unknown languages have none.
    @MainActor static func parts(of code: String, language: String?) -> [(range: NSRange, color: NSColor)] {
        guard code.utf16.count < 30_000, let family = family(of: code, language: language) else { return [] }
        if patterns[family] == nil {
            let rules = rules(family)
            guard let pattern = try? NSRegularExpression(pattern: rules.map { "(" + $0.pattern + ")" }.joined(separator: "|"))
            else { return [] }
            patterns[family] = (pattern, rules.map(\.color))
        }
        guard let (pattern, colors) = patterns[family] else { return [] }
        return pattern.matches(in: code, range: NSRange(location: 0, length: code.utf16.count)).compactMap { match in
            colors.indices.first { match.range(at: $0 + 1).location != NSNotFound }.map { (match.range, colors[$0]) }
        }
    }
}
