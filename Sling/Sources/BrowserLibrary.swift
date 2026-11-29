import Foundation
import SwiftUI
import AppKit

struct Bookmark: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var title: String
    var url: String
    var folder: String
    var dateAdded: Date

    init(id: UUID = UUID(), title: String, url: String, folder: String = "Favorites", dateAdded: Date = Date()) {
        self.id = id
        self.title = title
        self.url = url
        self.folder = folder
        self.dateAdded = dateAdded
    }
}

struct HistoryEntry: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var title: String
    var url: String
    var visitedAt: Date

    init(id: UUID = UUID(), title: String, url: String, visitedAt: Date = Date()) {
        self.id = id
        self.title = title
        self.url = url
        self.visitedAt = visitedAt
    }
}

@MainActor
final class BrowserLibrary: ObservableObject {
    @Published private(set) var bookmarks: [Bookmark] = []
    @Published private(set) var readingList: [Bookmark] = []
    @Published private(set) var history: [HistoryEntry] = []
    @Published var lastError: String?

    private let fileURL: URL

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser
        let folder = support.appendingPathComponent("Sling", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        fileURL = folder.appendingPathComponent("library.json")
        load()
    }

    func addBookmark(title: String, url: String, folder: String = "Favorites") {
        guard !url.isEmpty, !bookmarks.contains(where: { $0.url == url }) else { return }
        bookmarks.insert(Bookmark(title: title.isEmpty ? url : title, url: url, folder: folder), at: 0)
        save()
    }

    func removeBookmark(_ bookmark: Bookmark) {
        bookmarks.removeAll { $0.id == bookmark.id }
        save()
    }

    func isBookmarked(url: String) -> Bool {
        bookmarks.contains { $0.url == url }
    }

    func toggleBookmark(title: String, url: String) {
        if let existing = bookmarks.first(where: { $0.url == url }) {
            removeBookmark(existing)
        } else {
            addBookmark(title: title, url: url)
        }
    }

    func addReadingList(title: String, url: String) {
        guard !url.isEmpty, !readingList.contains(where: { $0.url == url }) else { return }
        readingList.insert(Bookmark(title: title.isEmpty ? url : title, url: url, folder: "Reading List"), at: 0)
        save()
    }

    func removeReadingList(_ item: Bookmark) {
        readingList.removeAll { $0.id == item.id }
        save()
    }

    func isInReadingList(url: String) -> Bool {
        readingList.contains { $0.url == url }
    }

    func toggleReadingList(title: String, url: String) {
        if let existing = readingList.first(where: { $0.url == url }) {
            removeReadingList(existing)
        } else {
            addReadingList(title: title, url: url)
        }
    }

    func recordVisit(url: String, title: String) {
        guard !url.isEmpty, !url.hasPrefix("about:") else { return }
        if let index = history.firstIndex(where: { $0.url == url && abs($0.visitedAt.timeIntervalSinceNow) < 30 }) {
            history[index].visitedAt = Date()
            history[index].title = title.isEmpty ? history[index].title : title
        } else {
            history.insert(HistoryEntry(title: title.isEmpty ? url : title, url: url), at: 0)
        }
        if history.count > 5000 { history.removeLast(history.count - 5000) }
        save()
    }

    func clearHistory() {
        history.removeAll()
        save()
    }

    func merge(bookmarks importedBookmarks: [Bookmark], readingList importedReadingList: [Bookmark], history importedHistory: [HistoryEntry]) {
        var knownURLs = Set(bookmarks.map(\.url))
        for item in importedBookmarks where !knownURLs.contains(item.url) {
            bookmarks.append(item)
            knownURLs.insert(item.url)
        }
        var knownReading = Set(readingList.map(\.url))
        for item in importedReadingList where !knownReading.contains(item.url) {
            readingList.append(item)
            knownReading.insert(item.url)
        }
        var knownHistory = Set(history.map { "\($0.url)|\($0.visitedAt.timeIntervalSince1970)" })
        for item in importedHistory where !knownHistory.contains("\(item.url)|\(item.visitedAt.timeIntervalSince1970)") {
            history.append(item)
            knownHistory.insert("\(item.url)|\(item.visitedAt.timeIntervalSince1970)")
        }
        history.sort { $0.visitedAt > $1.visitedAt }
        if history.count > 5000 { history.removeLast(history.count - 5000) }
        bookmarks.sort { $0.dateAdded > $1.dateAdded }
        readingList.sort { $0.dateAdded > $1.dateAdded }
        save()
    }

    func save() {
        do {
            let data = try JSONEncoder().encode(SlingLibraryData(bookmarks: bookmarks, readingList: readingList, history: history))
            try data.write(to: fileURL, options: .atomic)
        } catch {
            lastError = "Could not save your library: \(error.localizedDescription)"
        }
    }

    func revealDataFolder() {
        let folder = fileURL.deletingLastPathComponent()
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(SlingLibraryData.self, from: data) else { return }
        bookmarks = decoded.bookmarks
        readingList = decoded.readingList
        history = decoded.history
    }
}

private struct SlingLibraryData: Codable {
    var bookmarks: [Bookmark]
    var readingList: [Bookmark]
    var history: [HistoryEntry]
}
