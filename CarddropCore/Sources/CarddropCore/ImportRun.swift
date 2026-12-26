import Foundation

#if os(Linux)
import Glibc
#else
import Darwin
#endif

public struct ImportResult: Sendable {
    public enum Status: Equatable, Sendable {
        case finished, cancelled
        case stopped(StopReason)
    }

    public enum StopReason: Equatable, Sendable {
        case diskFull, missingDestination
        case missingCardFolder(URL)
    }

    public enum Outcome: Equatable, Sendable {
        case copied(url: URL, sha256: Data, renamed: Bool, datesKept: Bool)
        case failed(FileCopyError)
        case notAttempted
        case leftOut(ImportAction)
    }

    public fileprivate(set) var status = Status.finished
    /// One entry per planned file, in plan order.
    public fileprivate(set) var files: [(source: URL, outcome: Outcome)] = []
    public fileprivate(set) var copiedCount = 0
    public fileprivate(set) var duplicateCount = 0
    public fileprivate(set) var failedCount = 0
    public fileprivate(set) var renamedCount = 0
    public fileprivate(set) var flushFailures: [URL] = []

    fileprivate init(_ plan: ImportPlan) {
        for item in plan.files {
            let action = item.action
            files.append((item.file.url, action.willCopy ? .notAttempted : .leftOut(action)))
            if action == .skipDuplicate { duplicateCount += 1 }
            if case .failed = action { failedCount += 1 }
        }
    }
}

/// Runs the ready files in order. Progress counts up to twice the plan's copySize.
/// Cancel the calling task to stop and keep completed copies.
public func runImport(
    _ plan: ImportPlan, progress: (PlannedFile, Int64) -> Void = { _, _ in }
) -> ImportResult {
    ImportRunner().run(plan, progress: progress)
}

struct ImportRunner {
    var copier = FileCopier()
    var flushFolder: (URL) throws -> Void = syncFolder
    var unlinkTemporary: (String) -> Int32 = { unlink($0) }

    func run(
        _ plan: ImportPlan, progress: (PlannedFile, Int64) -> Void = { _, _ in }
    ) -> ImportResult {
        var result = ImportResult(plan)
        var folders = ImportFolders(destination: plan.destination, unlinkTemporary: unlinkTemporary)
        var done: Int64 = 0

        for (index, item) in plan.files.enumerated() where item.action.willCopy {
            let file = item.file
            let cardFolder = file.url.deletingLastPathComponent()
            if Task.isCancelled {
                result.status = .cancelled
                break
            }
            if let reason = folders.missingFolder(onCard: cardFolder) {
                result.status = .stopped(reason)
                break
            }

            let start = done
            progress(item, start)
            do {
                try folders.prepare(item.folder)
                let copy = try copier.copy(
                    from: file.url, to: item.folder, named: item.name, expectedSize: file.size
                ) { phase, bytes in
                    done = start + (phase == .verifying ? file.size : 0) + bytes
                    progress(item, done)
                }
                folders.toFlush.insert(item.folder)
                let url = item.folder.appendingPathComponent(item.name, isDirectory: false)
                let renamed = item.name != file.name
                result.files[index].outcome = .copied(
                    url: url, sha256: copy.sha256, renamed: renamed, datesKept: copy.datesKept)
                result.copiedCount += 1
                if renamed { result.renamedCount += 1 }
            } catch FileCopyError.cancelled, is CancellationError {
                result.status = .cancelled
                break
            } catch {
                let underlying = (error as? CocoaError)?.underlying as? POSIXError
                let failure =
                    error as? FileCopyError ?? destinationError(underlying?.code.rawValue ?? EIO)
                result.files[index].outcome = .failed(failure)
                result.failedCount += 1
                let end = start + 2 * file.size
                if done < end {
                    done = end
                    progress(item, done)
                }
                if failure == .diskFull {
                    result.status = .stopped(.diskFull)
                    break
                }
            }
            if let reason = folders.missingFolder(onCard: cardFolder) {
                result.status = .stopped(reason)
                break
            }
        }
        for folder in folders.toFlush.sorted(by: { $0.path > $1.path }) {
            do {
                try flushFolder(folder)
            } catch {
                result.flushFailures.append(folder)
            }
        }
        return result
    }
}

private struct ImportFolders {
    let destination: URL
    let unlinkTemporary: (String) -> Int32
    var cleaned = Set<URL>()
    var toFlush = Set<URL>()

    func missingFolder(onCard card: URL) -> ImportResult.StopReason? {
        func missing(_ folder: URL) -> Bool {
            var info = stat()
            guard folder.isFileURL else { return true }
            guard lstat(folder.path, &info) == 0 else { return errno == ENOENT || errno == ENOTDIR }
            return info.st_mode & mode_t(S_IFMT) != mode_t(S_IFDIR)
        }
        if missing(destination) { return .missingDestination }
        if missing(card) { return .missingCardFolder(card) }
        return nil
    }

    mutating func prepare(_ folder: URL) throws {
        var parent = destination
        for name in folder.pathComponents.dropFirst(destination.pathComponents.count) {
            try Task.checkCancellation()
            let child = parent.appendingPathComponent(name, isDirectory: true)
            var info = stat()
            if lstat(child.path, &info) == 0 {
                guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else {
                    throw FileCopyError.destinationError(ENOTDIR)
                }
            } else {
                guard errno == ENOENT, mkdir(child.path, 0o777) == 0 else {
                    throw destinationError()
                }
                toFlush.insert(parent)
            }
            parent = child
        }
        guard !cleaned.contains(folder) else { return }
        try removeTemporaryFiles(in: folder)
        cleaned.insert(folder)
    }

    private mutating func removeTemporaryFiles(in folder: URL) throws {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
        else { return }
        let prefix = FileCopier.temporaryPrefix
        for name in names {
            try Task.checkCancellation()
            guard name.hasPrefix(prefix), name.utf8.count == prefix.utf8.count + 36,
                UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
            else { continue }
            let path = folder.appendingPathComponent(name, isDirectory: false).path
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG)
            else { continue }
            if unlinkTemporary(path) == 0 { toFlush.insert(folder) }
        }
    }
}

private func syncFolder(_ folder: URL) throws {
    let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw destinationError() }
    defer { close(fd) }
    try flush(fd)
}
