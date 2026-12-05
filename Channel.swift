import Foundation

struct Channel: Identifiable, Hashable {
    let id = UUID()
    let name: String
    let streamURL: URL
    let group: String?
    let logoURL: URL?
}
