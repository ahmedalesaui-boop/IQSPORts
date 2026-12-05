import Foundation
import SwiftUI
import Security

// MARK: - نماذج مساعدة

private struct CachedChannel: Codable {
    let name: String
    let url: String
    let group: String?
    let logo: String?
}

private enum PlaylistError: LocalizedError {
    case message(String)
    case badStatus(Int)

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        case .badStatus(let code): return "الخادم رد برمز \(code)."
        }
    }
}

private enum Keychain {
    static func save(_ value: String, for key: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }

    static func load(_ key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(_ key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - المتجر

@MainActor
final class PlaylistStore: ObservableObject {

    /// رابط ملف الأكواد. يقبل التطبيق عدة صيغ:
    /// JSON مثل { "22455": "رابط" }، أو أسطر مثل 22455=رابط أو 22455|رابط أو 22455,رابط
    static let codesEndpoint = "https://vitalscop.com/index.txt"

    @Published var channels: [Channel] = []
    @Published var groups: [String] = []
    @Published var selectedChannel: Channel?
    @Published var searchText = ""
    @Published var selectedGroup: String?
    @Published var showFavoritesOnly = false
    @Published var favorites: Set<String> = []
    @Published var isLoading = false
    @Published var hasSource = false
    @Published var errorMessage: String?

    private let favoritesKey = "favoriteStreams"
    private let sourceKey = "playlistSource"

    private var cacheURL: URL {
        FileManager.default
            .urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("channels.json")
    }

    init() {
        favorites = Set(UserDefaults.standard.stringArray(forKey: favoritesKey) ?? [])
        hasSource = Keychain.load(sourceKey) != nil
        Task { await restore() }
    }

    // MARK: - التصفية

    var filteredChannels: [Channel] {
        channels.filter { channel in
            if showFavoritesOnly && !favorites.contains(channel.streamURL.absoluteString) {
                return false
            }
            if let group = selectedGroup, channel.group != group {
                return false
            }
            if !searchText.isEmpty && !channel.name.localizedCaseInsensitiveContains(searchText) {
                return false
            }
            return true
        }
    }

    // MARK: - المفضلة

    func isFavorite(_ channel: Channel) -> Bool {
        favorites.contains(channel.streamURL.absoluteString)
    }

    func toggleFavorite(_ channel: Channel) {
        let key = channel.streamURL.absoluteString
        if favorites.contains(key) {
            favorites.remove(key)
        } else {
            favorites.insert(key)
        }
        UserDefaults.standard.set(Array(favorites), forKey: favoritesKey)
    }

    // MARK: - فتح القائمة (رابط أو رمز وصول)

    func open(_ rawInput: String, silent: Bool = false) async {
        let input = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return }

        if !silent { isLoading = true }
        defer { if !silent { isLoading = false } }

        do {
            let address = try await resolve(input)
            guard let url = URL(string: address),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
                throw PlaylistError.message("رابط القائمة غير صحيح.")
            }

            let data = try await fetchData(url)
            let text = String(decoding: data, as: UTF8.self)
            let parsed = await Task.detached(priority: .userInitiated) {
                M3UParser.parse(text)
            }.value

            guard apply(parsed) else {
                throw PlaylistError.message("لم يتم العثور على قنوات صالحة في هذه القائمة.")
            }
            saveCache(parsed)
            Keychain.save(input, for: sourceKey)
            hasSource = true
            errorMessage = nil
        } catch {
            if !silent { errorMessage = error.localizedDescription }
        }
    }

    func refresh() async {
        guard let input = Keychain.load(sourceKey) else { return }
        await open(input)
    }

    func logout() {
        Keychain.delete(sourceKey)
        try? FileManager.default.removeItem(at: cacheURL)
        hasSource = false
        channels = []
        groups = []
        selectedChannel = nil
        selectedGroup = nil
        showFavoritesOnly = false
        searchText = ""
    }

    // MARK: - داخلي

    private func restore() async {
        guard let input = Keychain.load(sourceKey) else { return }
        let cached = loadCache()
        if !cached.isEmpty { _ = apply(cached) }
        await open(input, silent: true)
    }

    /// يحوّل المُدخل إلى رابط قائمة: الرابط يبقى كما هو، والرمز يُبحث عنه في ملف الأكواد.
    private func resolve(_ input: String) async throws -> String {
        let lower = input.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return input
        }

        guard !Self.codesEndpoint.isEmpty, let endpoint = URL(string: Self.codesEndpoint) else {
            throw PlaylistError.message("لم يتم ضبط مصدر الأكواد.")
        }
        let data = try await fetchData(endpoint)

        // 1) JSON: { "22455": "رابط" } أو { "22455": { "url": "رابط" } }
        if let table = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            if let value = table[input] as? String, let link = extractLink(value) {
                return link
            }
            if let item = table[input] as? [String: Any] {
                for key in ["url", "link", "playlist", "m3u"] {
                    if let value = item[key] as? String, let link = extractLink(value) {
                        return link
                    }
                }
            }
            throw PlaylistError.message("رمز الوصول غير صحيح.")
        }

        // 2) JSON: [ { "code": "22455", "url": "رابط" } ]
        if let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] {
            for item in list {
                let code = "\(item["code"] ?? item["id"] ?? "")"
                guard code == input else { continue }
                for key in ["url", "link", "playlist", "m3u"] {
                    if let value = item[key] as? String, let link = extractLink(value) {
                        return link
                    }
                }
            }
            throw PlaylistError.message("رمز الوصول غير صحيح.")
        }

        // 3) نص عادي: سطر لكل رمز، مثل 22455=رابط أو 22455|رابط أو 22455,رابط
        let text = String(decoding: data, as: UTF8.self)
        let separators = "=|,;:-> \t"
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix(input), line.count > input.count else { continue }
            let rest = line.dropFirst(input.count)
            guard let first = rest.first, separators.contains(first) else { continue }
            if let link = extractLink(String(rest)) {
                return link
            }
        }
        throw PlaylistError.message("رمز الوصول غير صحيح.")
    }

    /// يستخرج أول رابط http/https من نص.
    private func extractLink(_ value: String) -> String? {
        guard let range = value.range(of: "http", options: .caseInsensitive) else { return nil }
        let link = String(value[range.lowerBound...])
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"',")))
        return link.isEmpty ? nil : link
    }

    private func apply(_ parsed: [Channel]) -> Bool {
        guard !parsed.isEmpty else { return false }
        let previousURL = selectedChannel?.streamURL
        channels = parsed
        groups = Array(Set(parsed.compactMap { $0.group }.filter { !$0.isEmpty })).sorted()
        if let group = selectedGroup, !groups.contains(group) { selectedGroup = nil }
        selectedChannel = parsed.first(where: { $0.streamURL == previousURL }) ?? parsed.first
        return true
    }

    private func fetchData(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("VLC/3.0.20 LibVLC/3.0.20", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw PlaylistError.badStatus(http.statusCode)
        }
        return data
    }

    // MARK: - الحفظ المحلي

    private func saveCache(_ list: [Channel]) {
        let items = list.map {
            CachedChannel(name: $0.name, url: $0.streamURL.absoluteString,
                          group: $0.group, logo: $0.logoURL?.absoluteString)
        }
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: cacheURL, options: .atomic)
        }
    }

    private func loadCache() -> [Channel] {
        guard let data = try? Data(contentsOf: cacheURL),
              let items = try? JSONDecoder().decode([CachedChannel].self, from: data) else { return [] }
        return items.compactMap { item in
            guard let url = URL(string: item.url) else { return nil }
            return Channel(name: item.name, streamURL: url, group: item.group,
                           logoURL: item.logo.flatMap { URL(string: $0) })
        }
    }
}
