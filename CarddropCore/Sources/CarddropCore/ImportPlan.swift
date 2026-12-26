import Foundation

public struct CardFile: Sendable {
    public enum Kind: Int, Sendable {
        case raw, photo, video, xmp
    }

    public let url: URL
    public let size: Int64
    public let kind: Kind
    public let filingTime: CaptureTime
    public let flagged: Bool
    /// The time recorded in the file, without any correction.
    public let captureTime: CaptureTime?
    public let camera: String?

    public init(
        url: URL, size: Int64, kind: Kind, filingTime: CaptureTime, flagged: Bool,
        captureTime: CaptureTime? = nil, camera: String? = nil
    ) {
        self.url = url
        self.size = size
        self.kind = kind
        self.filingTime = filingTime
        self.flagged = flagged
        self.captureTime = captureTime
        self.camera = camera
    }

    var name: String { url.lastPathComponent }
    var details: FileDetails { details(named: name) }

    func details(named name: String) -> FileDetails {
        FileDetails(name: name, size: size, captureTime: captureTime, camera: camera)
    }
}

public protocol CaptureDetailsReader {
    func captureDetails(for url: URL) throws -> (time: CaptureTime?, camera: String?)
}

public enum ImportAction: Equatable, Sendable {
    case copy, copyWithNewName, copyDespiteWarning
    case skipDuplicate, unselected, possibleEdit, checking
    case failed(Failure)

    public enum Failure: Sendable {
        case unreadableCardFile, unreadableFolder, invalidName, invalidDate
    }

    public var willCopy: Bool {
        switch self {
        case .copy, .copyWithNewName, .copyDespiteWarning: true
        default: false
        }
    }
}

public struct PlannedFile: Sendable {
    public let file: CardFile
    public let folder: URL
    public let flagged: Bool
    public internal(set) var name: String
    public internal(set) var action: ImportAction
}

public struct ImportPlan: Sendable {
    public let destination: URL
    public internal(set) var files: [PlannedFile] = []
    public internal(set) var copyCount = 0
    public internal(set) var copySize: Int64 = 0
    public internal(set) var checkingCount = 0
    /// Card and destination URLs, starting with the sets that need the fewest bytes read.
    /// Hash the listed files, record each result and plan again until the list is empty.
    public internal(set) var filesToHash: [URL] = []
}

struct ImportSet {
    let folder: URL
    let invalidDate: Bool
    let flagged: Bool
    let files: [CardFile]
    let sidecars: [URL: [CardFile]]

    init(_ group: [CardFile], destination: URL, layout: [FolderPathPart]) throws {
        let media = group.filter { $0.kind != .xmp }.sorted { $0.kind.rawValue < $1.kind.rawValue }
        files = media.isEmpty ? group : media
        let date = files.first { !$0.flagged } ?? files[0]
        flagged = date.flagged
        if let day = try? date.filingTime.folderDate() {
            let path = try day.folderPath(layout: layout)
            folder = destination.appendingPathComponent(path, isDirectory: true)
            invalidDate = false
        } else {
            folder = destination
            invalidDate = true
        }

        var attached: [URL: [CardFile]] = [:]
        if let first = media.first {
            for xmp in group where xmp.kind == .xmp {
                let key = fileNameComparisonKey(xmp.url.deletingPathExtension().lastPathComponent)
                let owner = media.first { fileNameComparisonKey($0.name) == key } ?? first
                attached[owner.url, default: []].append(xmp)
            }
        }
        sidecars = attached
    }

    func decide(_ action: (CardFile, ImportAction?) throws -> ImportAction) rethrows
        -> [PlannedFile]
    {
        func item(_ file: CardFile, following owner: ImportAction? = nil) throws -> PlannedFile {
            PlannedFile(
                file: file, folder: folder, flagged: flagged, name: file.name,
                action: try action(file, owner))
        }

        var results: [PlannedFile] = []
        var matchingSidecars: [Int] = []
        for file in files {
            let owner = try item(file)
            for xmp in sidecars[file.url] ?? [] {
                let sidecar = try item(xmp, following: owner.action)
                if owner.action.willCopy && sidecar.action == .skipDuplicate {
                    matchingSidecars.append(results.count)
                }
                results.append(sidecar)
            }
            results.append(owner)
        }
        if results.contains(where: {
            $0.action == .copyWithNewName || $0.action == .copyDespiteWarning
        }) {
            for index in matchingSidecars { results[index].action = .copyWithNewName }
        }
        return results
    }

    static func group(_ files: [CardFile]) throws -> [[CardFile]] {
        struct Key: Hashable {
            let folder: URL
            let stem: String
        }
        var originals: [URL: Set<String>] = [:]
        for file in files where file.kind != .xmp {
            try Task.checkCancellation()
            originals[file.url.deletingLastPathComponent(), default: []].insert(
                fileNameComparisonKey(file.name))
        }

        var groups: [[CardFile]] = []
        var indices: [Key: Int] = [:]
        for file in files {
            try Task.checkCancellation()
            let folder = file.url.deletingLastPathComponent()
            let parts = splitName(file.name, in: originals[folder] ?? [])
            let key = Key(folder: folder, stem: fileNameComparisonKey(parts.stem))
            if let index = indices[key] {
                groups[index].append(file)
            } else {
                indices[key] = groups.count
                groups.append([file])
            }
        }
        return groups
    }
}
