import Foundation

/// Reuse one planner for choice changes within a scan. Start a new one when files change.
public final class ImportPlanner {
    private let sets: [ImportSet]
    private let reader: any CaptureDetailsReader
    private var hashes: [URL: Data] = [:]
    private var unreadable: Set<URL> = []
    var hash: (URL) throws -> Data = sha256(of:)

    public init(
        files: [CardFile], destination: URL, layout: [FolderPathPart],
        reader: any CaptureDetailsReader
    ) throws {
        self.reader = reader
        let visible = files.filter { !$0.name.hasPrefix(".") }
        sets = try ImportSet.group(visible).map {
            try Task.checkCancellation()
            return try ImportSet($0, destination: destination, layout: layout)
        }
    }

    public func plan(
        unselected: Set<URL> = [], selectedDespiteWarning: Set<URL> = [],
        report: ([PlannedFile]) -> Void = { _ in }
    ) throws -> ImportPlan {
        try Task.checkCancellation()
        // Check a source before reporting it if a later set could request its hash.
        var lastUse: [URL: [Int64: Int]] = [:]
        for (index, set) in sets.enumerated() {
            try Task.checkCancellation()
            for file in set.files where !unselected.contains(file.url) {
                lastUse[set.folder, default: [:]][file.size] = index
                for xmp in set.sidecars[file.url] ?? [] where !unselected.contains(xmp.url) {
                    lastUse[set.folder, default: [:]][xmp.size] = index
                }
            }
        }

        var plan = ImportPlan()
        var folders: [URL: Folder] = [:]
        for (index, set) in sets.enumerated() {
            try Task.checkCancellation()
            let folder = try folders[set.folder] ?? Folder(set.folder)
            folders[set.folder] = folder
            var mediaHashes = Set<Data>()

            func action(for file: CardFile, following owner: ImportAction?) throws -> ImportAction {
                try Task.checkCancellation()
                if folder.unreadable { return .failed(.unreadableFolder) }
                if unselected.contains(file.url) { return .unselected }
                if let owner, !owner.willCopy { return owner }

                let result = try decision(
                    for: file, in: folder, following: owner,
                    selected: selectedDespiteWarning.contains(file.url))
                let later = (lastUse[set.folder]?[file.size] ?? index) > index
                let sibling =
                    owner == nil
                    && set.files.contains {
                        $0.size == file.size && $0.url != file.url && !unselected.contains($0.url)
                    }
                guard result.willCopy || result == .possibleEdit else { return result }
                guard sibling || (later && result.willCopy) else { return result }
                guard let hash = try digest(file.url) else { return .failed(.unreadableCardFile) }
                if sibling && mediaHashes.contains(hash) { return .skipDuplicate }
                if sibling && result.willCopy { mediaHashes.insert(hash) }
                return result
            }

            var results = try set.decide(action)
            folder.assignNames(to: &results)
            try Task.checkCancellation()
            report(results)
            plan.files += results
            for result in results where result.action.willCopy {
                plan.copyCount += 1
                plan.copySize += result.file.size
            }
        }
        try Task.checkCancellation()
        return plan
    }

    private func decision(
        for file: CardFile, in folder: Folder, following owner: ImportAction?, selected: Bool
    ) throws -> ImportAction {
        guard !unreadable.contains(file.url),
            FileManager.default.isReadableFile(atPath: file.url.path)
        else {
            return .failed(.unreadableCardFile)
        }
        let photoDecision: DuplicateDecision? = owner.map {
            $0 == .copy ? .import : .importWithNewName
        }
        do {
            let decision = try folder.files.decision(
                for: file.details(named: file.name), photoDecision: photoDecision,
                captureDetails: { existing in
                    guard folder.sources[existing.name] == nil else { return existing }
                    let url = folder.url(for: existing)
                    guard !unreadable.contains(url),
                        let capture = try read({ try reader.captureDetails(for: url) })
                    else { return existing }
                    return FileDetails(
                        name: existing.name, size: existing.size, captureTime: capture.time,
                        camera: capture.camera)
                },
                cardHash: { () throws -> Data? in
                    guard let hash = try digest(file.url) else {
                        throw FileCopyError.sourceUnreadable
                    }
                    return hash
                },
                destinationHash: { try digest(folder.url(for: $0)) })
            switch decision {
            case .import: return folder.contains(file.name) ? .copyWithNewName : .copy
            case .importWithNewName: return .copyWithNewName
            case .skip: return .skipDuplicate
            case .leaveUnselected: return selected ? .copyDespiteWarning : .possibleEdit
            }
        } catch FileCopyError.sourceUnreadable {
            return .failed(.unreadableCardFile)
        }
    }

    private func digest(_ url: URL) throws -> Data? {
        try Task.checkCancellation()
        if let result = hashes[url] { return result }
        if unreadable.contains(url) { return nil }
        guard let result = try read({ try hash(url) }) else {
            unreadable.insert(url)
            return nil
        }
        hashes[url] = result
        return result
    }

    private func read<T>(_ body: () throws -> T) throws -> T? {
        do {
            return try body()
        } catch FileCopyError.cancelled, is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return nil
        }
    }
}

private final class Folder {
    let path: URL
    var unreadable = false
    var files = DestinationFolder()
    var sources: [String: URL] = [:]
    private var taken: Set<String> = []

    init(_ path: URL) throws {
        self.path = path
        var info = stat()
        guard lstat(path.path, &info) == 0 else {
            unreadable = errno != ENOENT
            return
        }
        guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
            let entries = try? FileManager.default.contentsOfDirectory(
                at: path, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        else {
            unreadable = true
            return
        }
        for entry in entries {
            try Task.checkCancellation()
            let name = entry.lastPathComponent
            taken.insert(fileNameComparisonKey(name))
            if lstat(entry.path, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) {
                files.add(FileDetails(name: name, size: Int64(info.st_size)))
            }
        }
    }

    func url(for file: FileDetails) -> URL {
        sources[file.name] ?? path.appendingPathComponent(file.name, isDirectory: false)
    }

    func contains(_ name: String) -> Bool {
        taken.contains(fileNameComparisonKey(name))
    }

    func assignNames(to results: inout [PlannedFile]) {
        let copying = results.indices.filter { results[$0].action.willCopy }
        do {
            let names = try destinationFileNames(
                for: copying.map { results[$0].name }, taken: taken)
            for (index, name) in zip(copying, names) {
                if results[index].name != name && results[index].action == .copy {
                    results[index].action = .copyWithNewName
                }
                results[index].name = name
                let file = results[index].file
                taken.insert(fileNameComparisonKey(name))
                files.add(file.details(named: name))
                sources[name] = file.url
            }
        } catch {
            for index in copying { results[index].action = .failed(.invalidName) }
        }
    }
}
