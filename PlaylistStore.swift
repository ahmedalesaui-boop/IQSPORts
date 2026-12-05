import Foundation
import SwiftUI

@MainActor
final class PlaylistStore: ObservableObject {
    @Published var channels: [Channel] = []
    @Published var selectedChannel: Channel?
    @Published var searchText = ""
    @Published var errorMessage: String?

    var filteredChannels: [Channel] {
        guard !searchText.isEmpty else { return channels }
        return channels.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
    }

    func loadPlaylist(from url: URL) async {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

        do {
            let data = try Data(contentsOf: url)
            let text = String(decoding: data, as: UTF8.self)
            let parsed = M3UParser.parse(text)
            guard !parsed.isEmpty else {
                errorMessage = "لم يتم العثور على روابط قنوات صالحة في الملف."
                return
            }
            channels = parsed
            selectedChannel = parsed.first
            errorMessage = nil
        } catch {
            errorMessage = "تعذر قراءة الملف: \(error.localizedDescription)"
        }
    }

    func loadPlaylist(from address: String) async {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            errorMessage = "أدخل رابط قائمة صحيحاً يبدأ بـ http أو https."
            return
        }

        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 30
            let (data, _) = try await URLSession.shared.data(for: request)
            let text = String(decoding: data, as: UTF8.self)
            let parsed = M3UParser.parse(text)
            guard !parsed.isEmpty else {
                errorMessage = "الرابط لا يحتوي على قنوات M3U صالحة."
                return
            }
            channels = parsed
            selectedChannel = parsed.first
            errorMessage = nil
        } catch {
            errorMessage = "فشل تحميل القائمة: \(error.localizedDescription)"
        }
    }
}
