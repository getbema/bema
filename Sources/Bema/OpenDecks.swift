import Foundation

/// The decks open in PowerPoint and Keynote, and whether the one Bema has loaded is still among them.
/// Pure, so following the apps can be tested without them.
enum OpenDecks {
    /// One deck per line, as the apps' scripts return them: a file path that exists, or (PowerPoint) the
    /// web address of a deck opened from OneDrive, SharePoint or Teams. Anything else is left out.
    static func urls(fromLines text: String, keep: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [URL] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let name = String(line)
            if let cloud = CloudDeck.url(fromFullName: name) { return cloud }
            guard name.hasPrefix("/"), keep(name) else { return nil }
            return URL(fileURLWithPath: name)
        }
    }

    /// The deck in front first, then the others in each app's order, each once.
    static func merge(front: URL?, _ lists: [[URL]]) -> [URL] {
        var out: [URL] = []
        for url in [front].compactMap({ $0 }) + lists.flatMap({ $0 }) where !out.contains(where: { same($0, url) }) {
            out.append(url)
        }
        return out
    }

    /// The loaded deck was closed in its app. `open` is nil when the apps couldn't be asked: then nothing
    /// is assumed, so a busy app never closes the deck in Bema.
    static func wasClosed(loaded: URL?, open: [URL]?) -> Bool {
        guard let loaded, let open else { return false }
        return !open.contains { same($0, loaded) }
    }

    /// Open decks other than the loaded one: what the deck menu offers to switch to.
    static func others(open: [URL], loaded: URL?) -> [URL] {
        guard let loaded else { return open }
        return open.filter { !same($0, loaded) }
    }

    static func same(_ a: URL, _ b: URL) -> Bool {
        if a.isFileURL && b.isFileURL {
            return a.standardizedFileURL.resolvingSymlinksInPath().path == b.standardizedFileURL.resolvingSymlinksInPath().path
        }
        return a.absoluteString == b.absoluteString
    }
}
