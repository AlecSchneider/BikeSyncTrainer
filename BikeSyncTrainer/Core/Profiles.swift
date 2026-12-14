import Foundation

struct Profiles {
    let file: URL

    func read() throws -> [Rider] {
        do {
            return try JSONDecoder().decode([Rider].self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile { return [] }
    }

    func archiveUnreadable() throws {
        do { _ = try read() }
        catch is DecodingError {
            let backup = file.deletingLastPathComponent().appending(path: "riders-\(UUID()).json")
            try FileManager.default.moveItem(at: file, to: backup)
        }
    }

    func save(_ riders: [Rider]) throws {
        var folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        try JSONEncoder().encode(riders).write(to: file, options: [.atomic, .completeFileProtection])
    }
}
