import Foundation

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
#if os(Linux)
import var CLinuxFileIO.O_DIRECT
import var CLinuxFileIO.RENAME_NOREPLACE
import func CLinuxFileIO.renameat2
import Glibc
#else
import Darwin
#endif

public struct FileCopyResult: Sendable {
    public let sha256: Data
    public let size: Int64
    public let datesKept: Bool
}

public enum FileCopyError: Error, Equatable {
    case nameTaken
    case sourceUnreadable
    case sourceSizeChanged
    case diskFull
    case checksumMismatch
    case cancelled
    case destinationError(Int32)
}

public enum FileCopyPhase: Sendable {
    case copying
    case verifying
}

/// Progress counts bytes from zero in each phase. Cancel the calling task to stop.
public func copyFile(
    from source: URL, to folder: URL, named name: String,
    progress: (FileCopyPhase, Int64) -> Void = { _, _ in }
) throws -> FileCopyResult {
    try FileCopier().copy(from: source, to: folder, named: name, progress: progress)
}

public func sha256(of file: URL) throws -> Data {
    try sha256(of: file) { _ in }
}

public enum FileHash: Equatable, Sendable {
    case sha256(Data)
    case unreadable
}

/// Reports each result with the cumulative bytes read. Cancel the calling task to stop.
public func hashFiles(_ files: [URL], report: (URL, FileHash, Int64) -> Void) throws {
    var bytes: Int64 = 0
    for file in files {
        try Task.checkCancellation()
        let start = bytes
        let result: FileHash
        do {
            result = .sha256(try sha256(of: file) { bytes = start + $0 })
        } catch FileCopyError.cancelled {
            throw CancellationError()
        } catch {
            result = .unreadable
        }
        try Task.checkCancellation()
        report(file, result, bytes)
    }
}

private func sha256(of file: URL, progress: (Int64) -> Void) throws -> Data {
    try withSource(file) { fd, info in
        try FileCopier().digest(
            fd, size: Int64(info.st_size), phase: .copying, progress: { _, done in progress(done) })
    }
}

private func withSource<T>(_ file: URL, _ body: (Int32, stat) throws -> T) throws -> T {
    guard file.isFileURL else { throw FileCopyError.sourceUnreadable }
    let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
    guard fd >= 0 else { throw FileCopyError.sourceUnreadable }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
        throw FileCopyError.sourceUnreadable
    }
    return try body(fd, info)
}

func destinationError(_ code: Int32 = errno) -> FileCopyError {
    switch code {
    case ENOSPC, EDQUOT: .diskFull
    case EEXIST, ENOTEMPTY: .nameTaken
    default: .destinationError(code)
    }
}

private func checkCancellation() throws {
    if Task.isCancelled { throw FileCopyError.cancelled }
}

struct FileCopier {
    static let temporaryPrefix = ".carddrop-"
    private static let chunkSize = 1024 * 1024

    enum Operation { case read, write, dates, rename }
    var failure: (Operation) -> Int32? = { _ in nil }

    private func perform<T: SignedInteger>(_ operation: Operation, _ call: @autoclosure () -> T)
        -> T
    {
        if let code = failure(operation) {
            errno = code
            return -1
        }
        return call()
    }

    func copy(
        from source: URL, to folder: URL, named name: String, expectedSize: Int64? = nil,
        progress: (FileCopyPhase, Int64) -> Void = { _, _ in }
    ) throws -> FileCopyResult {
        try validateFileName(name)
        guard folder.isFileURL else { throw FileCopyError.destinationError(EINVAL) }
        try checkCancellation()
        return try withSource(source) { input, original in
            let size = Int64(original.st_size)
            if let expectedSize, size != expectedSize { throw FileCopyError.sourceSizeChanged }
            let final = folder.appendingPathComponent(name, isDirectory: false).path
            let tempName = Self.temporaryPrefix + UUID().uuidString
            let temporary = folder.appendingPathComponent(tempName, isDirectory: false).path
            let fd = open(temporary, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC, 0o666)
            guard fd >= 0 else { throw destinationError() }
            var published = false
            defer {
                if !published && sameFile(fd, temporary) { unlink(temporary) }
                close(fd)
            }

            try disableCaching(fd)
            let hash = try digest(input, size: size, phase: .copying, progress: progress) { bytes in
                try writeAll(bytes, to: fd)
            }
            try flush(fd)
            #if os(Linux)
            try disableCaching(fd)
            #endif
            guard lseek(fd, 0, SEEK_SET) == 0 else { throw destinationError() }
            let verified = try digest(fd, size: size, phase: .verifying, progress: progress)
            guard verified == hash else { throw FileCopyError.checksumMismatch }

            var saved = stat()
            let kept = perform(.dates, setDates(fd, original)) == 0
                && fstat(fd, &saved) == 0 && datesMatch(saved, original)
            try checkCancellation()
            guard sameFile(fd, temporary) else { throw FileCopyError.destinationError(ESTALE) }
            try publish(temporary, as: final)
            published = true
            return FileCopyResult(sha256: hash, size: size, datesKept: kept)
        }
    }

    fileprivate func digest(
        _ fd: Int32, size: Int64, phase: FileCopyPhase,
        progress: (FileCopyPhase, Int64) -> Void = { _, _ in },
        consume: (UnsafeRawBufferPointer) throws -> Void = { _ in }
    ) throws -> Data {
        let buffer = UnsafeMutableRawPointer.allocate(
            byteCount: Self.chunkSize, alignment: Int(getpagesize()))
        defer { buffer.deallocate() }
        var hash = SHA256()
        var done: Int64 = 0
        let wrongSize: FileCopyError = phase == .copying ? .sourceSizeChanged : .checksumMismatch
        while done < size {
            try checkCancellation()
            let count = perform(.read, read(fd, buffer, Self.chunkSize))
            if count < 0 {
                if errno == EINTR { continue }
                throw phase == .copying ? FileCopyError.sourceUnreadable : destinationError()
            }
            guard count > 0, count <= size - done else { throw wrongSize }
            let bytes = UnsafeRawBufferPointer(start: buffer, count: count)
            hash.update(bufferPointer: bytes)
            try consume(bytes)
            done += Int64(count)
            progress(phase, done)
        }
        try checkCancellation()
        var info = stat()
        guard fstat(fd, &info) == 0 else {
            throw phase == .copying ? FileCopyError.sourceUnreadable : destinationError()
        }
        guard info.st_size == size else { throw wrongSize }
        return Data(hash.finalize())
    }

    private func writeAll(_ bytes: UnsafeRawBufferPointer, to fd: Int32) throws {
        #if os(Linux)
        // Buffer a short tail, then restore direct I/O after fsync.
        if !bytes.count.isMultiple(of: Int(getpagesize())) {
            guard fcntl(fd, F_SETFL, 0) == 0 else { throw destinationError() }
        }
        #endif
        var offset = 0
        while offset < bytes.count {
            let count = perform(
                .write, write(fd, bytes.baseAddress! + offset, bytes.count - offset))
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw destinationError(count == 0 ? EIO : errno) }
            offset += count
        }
    }

    private func publish(_ temporary: String, as final: String) throws {
        guard perform(.rename, renameExclusive(temporary, final)) != 0 else { return }
        guard errno == ENOTSUP else { throw destinationError() }
        var info = stat()
        guard lstat(final, &info) != 0 else { throw FileCopyError.nameTaken }
        guard errno == ENOENT, rename(temporary, final) == 0 else { throw destinationError() }
    }
}

private func sameFile(_ fd: Int32, _ path: String) -> Bool {
    var opened = stat()
    var named = stat()
    return fstat(fd, &opened) == 0 && lstat(path, &named) == 0
        && opened.st_dev == named.st_dev && opened.st_ino == named.st_ino
}

private func disableCaching(_ fd: Int32) throws {
    #if os(Linux)
    guard fcntl(fd, F_SETFL, O_DIRECT) == 0 else { throw destinationError() }
    #else
    guard fcntl(fd, F_NOCACHE, 1) == 0 else { throw destinationError() }
    #endif
}

func flush(_ fd: Int32) throws {
    #if os(macOS)
    if fcntl(fd, F_FULLFSYNC) == 0 { return }
    guard [ENOTSUP, EOPNOTSUPP, EINVAL, ENOTTY].contains(errno) else { throw destinationError() }
    #endif
    guard fsync(fd) == 0 else { throw destinationError() }
}

private func setDates(_ fd: Int32, _ original: stat) -> Int32 {
    #if os(Linux)
    return futimens(fd, [original.st_atim, original.st_mtim])
    #else
    var attributes = attrlist()
    attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
    attributes.commonattr = attrgroup_t(ATTR_CMN_CRTIME | ATTR_CMN_MODTIME)
    var times = (original.st_birthtimespec, original.st_mtimespec)
    return fsetattrlist(fd, &attributes, &times, MemoryLayout.size(ofValue: times), 0)
    #endif
}

func datesMatch(_ copy: stat, _ original: stat) -> Bool {
    func match(_ a: timespec, _ b: timespec) -> Bool {
        let difference = Duration.seconds(a.tv_sec) - .seconds(b.tv_sec)
            + .nanoseconds(a.tv_nsec - b.tv_nsec)
        return difference >= .seconds(-2) && difference <= .seconds(2)
    }
    #if os(Linux)
    return match(copy.st_mtim, original.st_mtim)
    #else
    return match(copy.st_birthtimespec, original.st_birthtimespec)
        && match(copy.st_mtimespec, original.st_mtimespec)
    #endif
}

private func renameExclusive(_ source: String, _ destination: String) -> Int32 {
    #if os(Linux)
    return renameat2(AT_FDCWD, source, AT_FDCWD, destination, UInt32(RENAME_NOREPLACE))
    #else
    return renamex_np(source, destination, UInt32(RENAME_EXCL))
    #endif
}
