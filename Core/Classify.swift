import Foundation

private func matches(_ s: String, _ pattern: String) -> Bool {
    s.range(of: pattern, options: .regularExpression) != nil
}

public func classify(_ raw: String) -> Kind {
    let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if matches(s, "^#([0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})$") { return .color }
    if s.count < 4096, !s.contains(where: \.isWhitespace),
        matches(s, "^(https?://[^/]+|[a-z][a-z0-9+.-]*://.+|mailto:.+@.+)"), URL(string: s) != nil
    {
        return .link
    }
    return looksLikeCode(String(s.prefix(4000))) ? .code : .text
}

private let codeStart =
    #"^\s*(import |from \S+ import|func |def |class |struct |enum |const |let |var |return\b|if \(|if .+:$|for \(|for .+:$|while |export |public |private |static |#include|#!/|<\?|</?[a-z][\w-]*[ >/]|SELECT |INSERT |UPDATE .+ SET|DELETE FROM|CREATE |FROM \w|WHERE |ORDER BY|git |npm |brew |cd |sudo |curl |docker |kubectl |swift |cargo |\$ |//|\{$|\}[;,)]*$)"#

func looksLikeCode(_ s: String) -> Bool {
    let lines = s.split(separator: "\n").prefix(40).filter { !$0.allSatisfy(\.isWhitespace) }
    guard !lines.isEmpty else { return false }
    let hits = lines.filter { l in
        let line = String(l)
        return matches(line, codeStart) || matches(line, #"[;{}]\s*$|\w\(.*\)\s*[;{]?$| => | -> |==|&&|\|\|"#)
    }.count
    return Double(hits) / Double(lines.count) >= 0.5 && (lines.count > 1 || matches(s, #"[(){};=/_-]"#))
}

public func title(for clip: Clip) -> String {
    switch clip.kind {
    case .link:
        guard let url = URL(string: clip.body.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return clip.body
        }
        let path = url.path.split(separator: "/").suffix(2).joined(separator: "/")
        let host = url.host() ?? url.absoluteString
        return path.isEmpty ? host : path.removingPercentEncoding ?? path
    case .file:
        let names = clip.body.split(separator: "\n").map { ($0 as NSString).lastPathComponent }
        return names.count == 1 ? names[0] : "\(names.count) files"
    default:
        let line = clip.body.split(separator: "\n").first { !$0.allSatisfy(\.isWhitespace) } ?? ""
        return String(line.trimmingCharacters(in: .whitespaces).prefix(120))
    }
}
