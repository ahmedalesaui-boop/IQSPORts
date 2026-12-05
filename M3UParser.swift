import Foundation

enum M3UParser {
    static func parse(_ text: String) -> [Channel] {
        let lines = text.components(separatedBy: .newlines)
        var result: [Channel] = []
        var pendingName: String?
        var pendingGroup: String?
        var pendingLogo: URL?

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            if line.hasPrefix("#EXTINF:") {
                let commaParts = line.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
                pendingName = commaParts.count > 1
                    ? String(commaParts[1]).trimmingCharacters(in: .whitespaces)
                    : "قناة بدون اسم"

                pendingGroup = attribute("group-title", in: line)
                if let logo = attribute("tvg-logo", in: line) {
                    pendingLogo = URL(string: logo)
                } else {
                    pendingLogo = nil
                }
            } else if !line.hasPrefix("#"), let url = URL(string: line),
                      ["http", "https", "rtsp"].contains(url.scheme?.lowercased() ?? "") {
                result.append(Channel(
                    name: pendingName ?? url.host ?? "قناة",
                    streamURL: url,
                    group: pendingGroup,
                    logoURL: pendingLogo
                ))
                pendingName = nil
                pendingGroup = nil
                pendingLogo = nil
            }
        }
        return result
    }

    private static func attribute(_ key: String, in line: String) -> String? {
        // Handles the common quoted M3U attribute format: key="value".
        let pattern = #"\b\#(NSRegularExpression.escapedPattern(for: key))="([^"]*)""#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let range = Range(match.range(at: 1), in: line) else { return nil }
        return String(line[range])
    }
}
