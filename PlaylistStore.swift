import Foundation
import SwiftUI
import Security

// MARK: - نماذج مساعدة

struct XtreamLogin: Codable {
    var server: String
    var username: String
    var password: String
}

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
    @Published var channels: [Channel] = []
    @Published var groups: [String] = []
    @Published var selectedChannel: Channel?
    @Published var searchText = ""
    @Published var selectedGroup: String?
    @Published var showFavoritesOnly = false
    @Published var favorites: Set<String> = []
    @Published var isLoading = false
    @Published var hasLogin = false
    @Published var errorMessage: String?

    private let addressKey = "lastPlaylistAddress"
    private let favoritesKey = "favoriteStreams"
    private let loginKey = "xtreamLogin"
    private var lastAddress: String?

    private static let pathSafe = CharacterSet.alphanumerics
        .union(CharacterSet(charactersIn: "-._~"))

    private var cacheURL: URL {
        FileManager.default
            .urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("channels.json")
    }

    init() {
        favorites = Set(UserDefaults.standard.stringArray(forKey: favoritesKey) ?? [])
        lastAddress = UserDefaults.standard.string(forKey: addressKey)
        hasLogin = loadLogin() != nil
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

    // MARK: - استعادة وتحديث

    var canRefresh: Bool {
        hasLogin
    }

    func refresh() async {
        if let login = loadLogin() {
            await loginXtream(server: login.server, username: login.username, password: login.password)
        }
    }

    func logout() {
        rememberSource(address: nil, login: nil)
        try? FileManager.default.removeItem(at: cacheURL)
        channels = []
        groups = []
        selectedChannel = nil
        selectedGroup = nil
        showFavoritesOnly = false
        searchText = ""
    }

    private func restore() async {
        guard let login = loadLogin() else { return }
        let cached = loadCache()
        if !cached.isEmpty { _ = apply(cached) }
        await loginXtream(server: login.server, username: login.username,
                          password: login.password, silent: true)
    }

    // MARK: - تحميل ملف

    func loadPlaylist(file url: URL) async {
        isLoading = true
        defer { isLoading = false }

        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

        do {
            let data = try Data(contentsOf: url)
            let text = String(decoding: data, as: UTF8.self)
            let parsed = await Task.detached(priority: .userInitiated) {
                M3UParser.parse(text)
            }.value
            if apply(parsed) {
                saveCache(parsed)
                rememberSource(address: nil, login: nil)
                errorMessage = nil
            } else {
                errorMessage = "لم يتم العثور على روابط قنوات صالحة في الملف."
            }
        } catch {
            errorMessage = "تعذر قراءة الملف: \(error.localizedDescription)"
        }
    }

    // MARK: - تحميل رابط M3U

    func loadPlaylist(address: String, silent: Bool = false) async {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            if !silent { errorMessage = "أدخل رابط قائمة صحيحاً يبدأ بـ http أو https." }
            return
        }

        if !silent { isLoading = true }
        defer { if !silent { isLoading = false } }

        do {
            let data = try await fetchData(url)
            let text = String(decoding: data, as: UTF8.self)
            let parsed = await Task.detached(priority: .userInitiated) {
                M3UParser.parse(text)
            }.value
            if apply(parsed) {
                saveCache(parsed)
                rememberSource(address: trimmed, login: nil)
                errorMessage = nil
            } else if !silent {
                errorMessage = "الرابط لا يحتوي على قنوات M3U صالحة."
            }
        } catch {
            if !silent { errorMessage = "فشل تحميل القائمة: \(error.localizedDescription)" }
        }
    }

    // MARK: - الدخول بالكود (Xtream)

    func loginXtream(server: String, username: String, password: String, silent: Bool = false) async {
        if !silent { isLoading = true }
        defer { if !silent { isLoading = false } }

        do {
            let base = try normalizedBase(server)
            let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
            let pass = password.trimmingCharacters(in: .whitespacesAndNewlines)

            // 1) التحقق من الحساب
            let infoData = try await fetchData(apiURL(base, user, pass, action: nil))
            guard let info = try jsonObject(infoData) as? [String: Any],
                  let userInfo = info["user_info"] as? [String: Any],
                  text(userInfo["auth"]) == "1" else {
                throw PlaylistError.message("بيانات الدخول غير صحيحة.")
            }
            let status = text(userInfo["status"])
            if !status.isEmpty && status.lowercased() != "active" {
                throw PlaylistError.message("الاشتراك غير فعّال (\(status)).")
            }
            let formats = (userInfo["allowed_output_formats"] as? [String]) ?? []
            let ext = formats.contains("m3u8") ? "m3u8" : "ts"

            // 2) التصنيفات
            var categoryNames: [String: String] = [:]
            if let data = try? await fetchData(apiURL(base, user, pass, action: "get_live_categories")),
               let cats = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] {
                for cat in cats {
                    categoryNames[text(cat["category_id"])] = text(cat["category_name"])
                }
            }

            // 3) القنوات
            let streamsData = try await fetchData(apiURL(base, user, pass, action: "get_live_streams"))
            guard let streams = try jsonObject(streamsData) as? [[String: Any]], !streams.isEmpty else {
                throw PlaylistError.message("لم يتم العثور على قنوات في هذا الحساب.")
            }

            let encUser = user.addingPercentEncoding(withAllowedCharacters: Self.pathSafe) ?? user
            let encPass = pass.addingPercentEncoding(withAllowedCharacters: Self.pathSafe) ?? pass

            var result: [Channel] = []
            result.reserveCapacity(streams.count)
            for item in streams {
                let id = text(item["stream_id"])
                guard !id.isEmpty,
                      let url = URL(string: "\(base)/live/\(encUser)/\(encPass)/\(id).\(ext)") else { continue }
                let name = text(item["name"])
                let icon = text(item["stream_icon"])
                result.append(Channel(
                    name: name.isEmpty ? "قناة \(id)" : name,
                    streamURL: url,
                    group: categoryNames[text(item["category_id"])],
                    logoURL: icon.isEmpty ? nil : URL(string: icon)
                ))
            }

            if apply(result) {
                saveCache(result)
                rememberSource(address: nil, login: XtreamLogin(server: base, username: user, password: pass))
                errorMessage = nil
            } else {
                throw PlaylistError.message("لم يتم العثور على قنوات في هذا الحساب.")
            }
        } catch {
            if !silent { errorMessage = error.localizedDescription }
        }
    }

    // MARK: - أدوات داخلية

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
        request.setValue("VLC/3.0.20 LibVLC/3.0.20", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw PlaylistError.badStatus(http.statusCode)
        }
        return data
    }

    private func jsonObject(_ data: Data) throws -> Any {
        do {
            return try JSONSerialization.jsonObject(with: data)
        } catch {
            throw PlaylistError.message("الرد ليس من سيرفر Xtream صالح. تأكد من العنوان والمنفذ.")
        }
    }

    private func normalizedBase(_ raw: String) throws -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw PlaylistError.message("أدخل عنوان السيرفر.") }
        let lower = value.lowercased()
        if !lower.hasPrefix("http://") && !lower.hasPrefix("https://") {
            value = "http://" + value
        }
        while value.hasSuffix("/") { value.removeLast() }
        guard let url = URL(string: value), url.host != nil else {
            throw PlaylistError.message("عنوان السيرفر غير صحيح.")
        }
        return value
    }

    private func apiURL(_ base: String, _ user: String, _ pass: String, action: String?) throws -> URL {
        guard var components = URLComponents(string: base + "/player_api.php") else {
            throw PlaylistError.message("عنوان السيرفر غير صحيح.")
        }
        var items = [
            URLQueryItem(name: "username", value: user),
            URLQueryItem(name: "password", value: pass)
        ]
        if let action { items.append(URLQueryItem(name: "action", value: action)) }
        components.queryItems = items
        guard let url = components.url else {
            throw PlaylistError.message("عنوان السيرفر غير صحيح.")
        }
        return url
    }

    private func text(_ value: Any?) -> String {
        guard let value, !(value is NSNull) else { return "" }
        return "\(value)".trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - الحفظ

    private func rememberSource(address: String?, login: XtreamLogin?) {
        lastAddress = address
        if let address {
            UserDefaults.standard.set(address, forKey: addressKey)
        } else {
            UserDefaults.standard.removeObject(forKey: addressKey)
        }
        if let login,
           let data = try? JSONEncoder().encode(login),
           let json = String(data: data, encoding: .utf8) {
            Keychain.save(json, for: loginKey)
        } else {
            Keychain.delete(loginKey)
        }
        hasLogin = (login != nil)
    }

    private func loadLogin() -> XtreamLogin? {
        guard let json = Keychain.load(loginKey),
              let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(XtreamLogin.self, from: data)
    }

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
