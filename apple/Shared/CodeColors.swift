import Foundation

/// Colours for the code in a block, one line at a time. It knows words and signs, not grammar, so typing stays fast.
nonisolated enum CodeColors {
    enum Kind { case comment, string, number, keyword, name }

    private struct Language {
        let tokens: NSRegularExpression
        let keywords: Set<String>
    }

    /// Longer lines are data, and colours would only slow them down.
    private static let longest = 2000

    static func tokens(in line: String, language: String) -> [(range: NSRange, kind: Kind)] {
        guard let language = languages[language], line.utf16.count <= longest else { return [] }
        let text = line as NSString
        return language.tokens.matches(in: line, range: NSRange(location: 0, length: text.length)).compactMap { match in
            // The groups stand in the order of the kinds; the last one is any word.
            for (group, kind) in [(1, Kind.comment), (2, .name), (3, .string), (4, .number)] where match.range(at: group).location != NSNotFound { return (match.range(at: group), kind) }
            let word = text.substring(with: match.range)
            if language.keywords.contains(word) { return (match.range, .keyword) }
            return word.first?.isUppercase == true && !language.keywords.isEmpty ? (match.range, .name) : nil
        }
    }

    /// The first word after the fence, as people write it: "```Python title=x".
    static func name(after fence: String) -> String {
        String(fence.drop { $0 == "`" || $0 == "~" || $0 == " " || $0 == "{" || $0 == "." }.prefix { !$0.isWhitespace && $0 != "}" && $0 != "," && $0 != ":" }).lowercased()
    }

    private static let slashes = #"//.*|/\*.*?(?:\*/|$)|^\s*\*(?:\s.*|/)?$"#
    private static let hash = #"(?<![\w$])#.*"#
    private static let quotes = #""(?:\\.|[^"\\])*"?|'(?:\\.|[^'\\])*'?"#
    private static let number = #"\b(?:0[xob][\da-fA-F_]+|\d[\d_]*(?:\.\d+)?(?:[eE][+-]?\d+)?)\b"#
    /// Nothing can match it.
    private static let never = #"(?!)"#

    private static func language(comment: String, name: String = never, string: String = quotes, _ keywords: String = "") -> Language {
        // `@name` is an annotation or a decorator.
        let source = "(\(comment))|(\(name))|(\(string))|(\(number))|@?[\\p{L}_$][\\w$]*"
        do { return Language(tokens: try NSRegularExpression(pattern: source), keywords: Set(keywords.split(separator: " ").map(String.init))) } catch { fatalError("invalid pattern \(source): \(error)") }
    }

    private static let languages: [String: Language] = {
        let back = quotes + #"|`(?:\\.|[^`\\])*`?"#
        // A single quote in Rust can begin a lifetime, and in SQL a double one is a name.
        let double = #""(?:\\.|[^"\\])*"?|'(?:\\.|[^'\\])'"#
        let script = "async await break case catch class const continue debugger default delete do else export extends false finally for from function get if import in instanceof let new null of return set static super switch this throw true try typeof undefined var void while with yield"
        let all: [(String, Language)] = [
            ("swift", language(comment: slashes, "actor any as associatedtype async await break case catch class continue default defer deinit do else enum extension fallthrough false fileprivate final for func get guard if import in indirect init inout internal is isolated lazy let mutating nil nonisolated open operator override private protocol public repeat required rethrows return self Self set some static struct subscript super switch throw throws true try typealias unowned var weak where while")),
            ("python py", language(comment: hash, #"False None True and as assert async await break case class continue def del elif else except finally for from global if import in is lambda match nonlocal not or pass raise return self try while with yield"#)),
            ("javascript js jsx mjs", language(comment: slashes, string: back, script)),
            ("typescript ts tsx", language(comment: slashes, string: back, script + " abstract any as asserts boolean declare enum implements infer interface is keyof namespace never number object private protected public readonly satisfies string symbol type unknown")),
            ("rust rs", language(comment: slashes, string: double, "as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while")),
            ("go golang", language(comment: slashes, string: back, "break case chan const continue default defer else fallthrough false for func go goto if import interface map nil package range return select struct switch true type var")),
            ("java kotlin kt scala dart c# cs csharp", language(comment: slashes, "abstract as async await base bool boolean break byte case catch char class companion const continue data default do double else enum extends false final finally float for fun if implements import in instanceof int interface internal is long namespace new null object open out override package private protected public readonly record return sealed short static string super suspend switch this throw throws true try typeof using val var virtual void when while with")),
            ("c h cpp c++ hpp objc", language(comment: slashes, "auto bool break case catch char class const constexpr continue default delete do double else enum extern false float for friend goto if inline int long namespace new nullptr operator private protected public return short signed sizeof static struct switch template this throw true try typedef typename union unsigned using virtual void volatile while")),
            ("php", language(comment: slashes + "|" + hash, "abstract array as break case catch class const continue default do echo else elseif extends false final finally fn for foreach function global if implements include interface isset match namespace new null private protected public readonly require return static switch throw trait true try use var while yield")),
            ("ruby rb", language(comment: hash, "alias and begin break case class def do else elsif end ensure false for if in module next nil not or redo rescue retry return self super then true undef unless until when while yield")),
            ("bash sh shell zsh console", language(comment: hash, name: #"\$\{?\w+\}?|(?<=\s)--?[a-zA-Z][\w-]*"#, "case cd do done echo elif else esac eval exec exit export fi for function if in local read return set shift source sudo then trap unset until while")),
            ("sql sqlite postgres postgresql mysql", language(comment: #"--.*|/\*.*?(?:\*/|$)"#, {
                let words = "add all alter and as asc begin between by case check column commit constraint create cross default delete desc distinct drop else end exists foreign from full group having if in index inner insert into is join key left like limit not null offset on or order outer primary references returning right rollback select set table then transaction union unique update using values view when where with"
                return words + " " + words.uppercased()
            }())),
            ("lua", language(comment: #"--.*"#, "and break do else elseif end false for function goto if in local nil not or repeat return then true until while")),
            ("json jsonc json5", language(comment: slashes, name: #""(?:\\.|[^"\\])*"(?=\s*:)"#, "true false null")),
            ("yaml yml", language(comment: hash, name: #"^\s*(?:- )?[\w./-]+(?=:(?:\s|$))"#, "true false null yes no")),
            ("toml ini", language(comment: hash + "|^\\s*;.*", name: #"^\s*\[.*\]|^\s*[\w.-]+(?=\s*=)"#, "true false")),
            ("css scss less", language(comment: slashes, name: #"[\w-]+(?=\s*:\s)|[.#][A-Za-z][\w-]*|--[\w-]+"#)),
            ("html xml svg vue", language(comment: #"<!--.*?(?:-->|$)"#, name: #"</?[A-Za-z][\w:.-]*|/?>"#)),
            ("dockerfile docker", language(comment: hash, "ADD ARG AS CMD COPY ENTRYPOINT ENV EXPOSE FROM HEALTHCHECK LABEL RUN SHELL USER VOLUME WORKDIR")),
            ("diff patch", language(comment: #"^-.*"#, name: #"^\+.*|^@@.*"#, string: never)),
        ]
        return Dictionary(all.flatMap { names, language in names.split(separator: " ").map { (String($0), language) } }, uniquingKeysWith: { first, _ in first })
    }()
}
