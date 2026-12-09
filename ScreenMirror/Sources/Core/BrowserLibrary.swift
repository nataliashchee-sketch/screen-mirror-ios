import Foundation
import Observation

/// Saved sites (bookmarks) and recently opened sites for the browser.
@MainActor
@Observable
final class BrowserLibrary {
    struct Site: Codable, Identifiable, Hashable {
        var url: URL
        var title: String
        var date: Date
        var id: String { BrowserLibrary.key(for: url) }
        var displayTitle: String { title.isEmpty ? (url.host() ?? url.absoluteString) : title }
        var host: String { (url.host() ?? "").replacingOccurrences(of: "www.", with: "") }
    }

    static let shared = BrowserLibrary()
    static let historyLimit = 60

    private(set) var bookmarks: [Site] = []
    private(set) var history: [Site] = []
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        bookmarks = load("browserBookmarks")
        history = load("browserHistory")
    }

    /// Same page = same address without the "#part".
    nonisolated static func key(for url: URL) -> String {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.fragment = nil
        var text = components?.string ?? url.absoluteString
        if text.hasSuffix("/") { text.removeLast() }
        return text.lowercased()
    }

    func isBookmarked(_ url: URL?) -> Bool {
        guard let url else { return false }
        let key = Self.key(for: url)
        return bookmarks.contains { $0.id == key }
    }

    func toggleBookmark(url: URL, title: String) {
        let key = Self.key(for: url)
        if let index = bookmarks.firstIndex(where: { $0.id == key }) {
            bookmarks.remove(at: index)
        } else {
            bookmarks.insert(Site(url: url, title: title, date: Date()), at: 0)
        }
        save(bookmarks, "browserBookmarks")
    }

    func removeBookmarks(at offsets: IndexSet) {
        for index in offsets.sorted(by: >) { bookmarks.remove(at: index) }
        save(bookmarks, "browserBookmarks")
    }

    func addToHistory(url: URL, title: String) {
        guard url.scheme?.hasPrefix("http") == true else { return }
        let key = Self.key(for: url)
        history.removeAll { $0.id == key }
        history.insert(Site(url: url, title: title, date: Date()), at: 0)
        if history.count > Self.historyLimit { history.removeLast(history.count - Self.historyLimit) }
        save(history, "browserHistory")
        // Keep bookmark titles fresh.
        if let index = bookmarks.firstIndex(where: { $0.id == key }), !title.isEmpty, bookmarks[index].title != title {
            bookmarks[index].title = title
            save(bookmarks, "browserBookmarks")
        }
    }

    func removeHistory(at offsets: IndexSet) {
        for index in offsets.sorted(by: >) { history.remove(at: index) }
        save(history, "browserHistory")
    }

    func clearHistory() {
        history.removeAll()
        save(history, "browserHistory")
    }

    private func load(_ key: String) -> [Site] {
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Site].self, from: data)) ?? []
    }

    private func save(_ sites: [Site], _ key: String) {
        defaults.set(try? JSONEncoder().encode(sites), forKey: key)
    }
}
