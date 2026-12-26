import Foundation

/// Reuse one planner for choice changes within a scan. Start a new one when files change.
public final class ImportPlanner {
    private let destination: URL
    private let sets: [ImportSet]
    private let reader: any CaptureDetailsReader
    private var captures: [URL: FileDetails] = [:]
    private var hashes: [URL: FileHash] = [:]

    public init(
        files: [CardFile], destination: URL, layout: [FolderPathPart],
        reader: any CaptureDetailsReader
    ) throws {
        self.destination = destination
        self.reader = reader
        let visible = files.filter { !$0.name.hasPrefix(".") }
        sets = try ImportSet.group(visible).map {
            try Task.checkCancellation()
            return try ImportSet($0, destination: destination, layout: layout)
        }
        if sets.allSatisfy(\.invalidDate) {
            _ = try CaptureTime(seconds: 0).folderDate().folderPath(layout: layout)
        }
    }

    /// Record a check result or the SHA-256 from a verified copy for this scan.
    public func record(_ result: FileHash, for url: URL) {
        hashes[url] = result
    }

    public func plan(
        unselected: Set<URL> = [], selectedDespiteWarning: Set<URL> = [],
        report: ([PlannedFile]) -> Void = { _ in }
    ) throws -> ImportPlan {
        try Task.checkCancellation()
        var plan = ImportPlan(destination: destination)
        var pending: [HashBatch] = []
        var folders: [URL: Folder] = [:]
        for set in sets {
            try Task.checkCancellation()
            if set.invalidDate {
                let failed = set.decide { _, _ in .failed(.invalidDate) }
                report(failed)
                plan.files += failed
                continue
            }
            let folder = try folders[set.folder] ?? Folder(set.folder)
            folders[set.folder] = folder
            var batch = HashBatch()
            var media: [CardFile] = []

            func action(for file: CardFile, following owner: ImportAction?) throws -> ImportAction {
                try Task.checkCancellation()
                if folder.unreadable { return .failed(.unreadableFolder) }
                if unselected.contains(file.url) { return .unselected }
                if let owner, !owner.willCopy { return owner }

                let result = try decision(
                    for: file, in: folder, following: owner, siblings: owner == nil ? media : [],
                    selected: selectedDespiteWarning.contains(file.url), batch: &batch)
                if owner == nil && result.willCopy { media.append(file) }
                return result
            }

            var results = try set.decide(action)
            if batch.urls.isEmpty {
                folder.assignNames(to: &results)
                for result in results where result.action.willCopy {
                    plan.copyCount += 1
                    plan.copySize += result.file.size
                }
            } else {
                pending.append(batch)
                for index in results.indices {
                    let action = results[index].action
                    guard action.willCopy || action == .checking else { continue }
                    results[index].action = .checking
                    plan.checkingCount += 1
                }
            }
            try Task.checkCancellation()
            report(results)
            plan.files += results
        }
        var requested = Set<URL>()
        for batch in pending.sorted(by: { $0.bytes < $1.bytes }) {
            try Task.checkCancellation()
            plan.filesToHash += batch.urls.filter { requested.insert($0).inserted }
        }
        try Task.checkCancellation()
        return plan
    }

    private func decision(
        for file: CardFile, in folder: Folder, following owner: ImportAction?, siblings: [CardFile],
        selected: Bool, batch: inout HashBatch
    ) throws -> ImportAction {
        let hash = hashes[file.url]
        guard hash != .unreadable, FileManager.default.isReadableFile(atPath: file.url.path) else {
            return .failed(.unreadableCardFile)
        }

        var missing: [URL] = []
        func matches(_ url: URL) -> Bool {
            let other = hashes[url]
            if other == .unreadable { return false }
            if let hash, let other { return hash == other }
            if hash == nil && missing.isEmpty { missing.append(file.url) }
            if other == nil { missing.append(url) }
            return false
        }

        let photoDecision: DuplicateDecision? = owner.map {
            $0 == .copy ? .import : .importWithNewName
        }
        let details = file.details
        let action: ImportAction
        switch try folder.files.decision(
            for: details, photoDecision: photoDecision,
            captureDetails: { try captureDetails(for: $0, in: folder) },
            matches: { matches(folder.url(for: $0)) })
        {
        case .skip: return .skipDuplicate
        case .import: action = folder.contains(file.name) ? .copyWithNewName : .copy
        case .importWithNewName: action = .copyWithNewName
        case .leaveUnselected: action = selected ? .copyDespiteWarning : .possibleEdit
        }
        for sibling in siblings where details.mayMatchContent(of: sibling.details) {
            if matches(sibling.url) { return .skipDuplicate }
        }
        guard !missing.isEmpty else { return action }
        batch.add(missing, size: file.size)
        return .checking
    }

    private func captureDetails(for existing: FileDetails, in folder: Folder) throws -> FileDetails
    {
        try Task.checkCancellation()
        guard folder.sources[existing.name] == nil else { return existing }
        let url = folder.url(for: existing)
        guard hashes[url] != .unreadable else { return existing }
        if let cached = captures[url] { return cached }
        let details: FileDetails
        do {
            let capture = try reader.captureDetails(for: url)
            details = FileDetails(
                name: existing.name, size: existing.size, captureTime: capture.time,
                camera: capture.camera)
        } catch FileCopyError.cancelled, is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            details = existing
        }
        captures[url] = details
        return details
    }
}

private struct HashBatch {
    var urls: [URL] = []
    var bytes: Int64 = 0
    private var seen = Set<URL>()

    mutating func add(_ missing: [URL], size: Int64) {
        for url in missing where seen.insert(url).inserted {
            urls.append(url)
            bytes += size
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
