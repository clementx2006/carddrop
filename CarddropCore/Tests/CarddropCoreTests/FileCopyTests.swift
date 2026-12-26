import Foundation
import Testing

@testable import CarddropCore

final class FileCopyTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString)
    private var source: URL { root.appendingPathComponent("source") }
    private var folder: URL { root.appendingPathComponent("copies") }
    private var final: URL { folder.appendingPathComponent("photo.jpg") }
    private let oldName = ".carddrop-00000000-0000-0000-0000-000000000000"
    private let other = Data("already here".utf8)
    private let bytes =
        Data(repeating: 97, count: 1_048_576)
        + Data(repeating: 98, count: 1_048_576) + Data("last bytes".utf8)

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try bytes.write(to: source)
        try other.write(to: folder.appendingPathComponent(oldName))
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    private func checkFiles(original: Data? = nil, result: Data? = nil, extra: URL? = nil) throws {
        #expect(try Data(contentsOf: source) == (original ?? bytes))
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == [
                "copies", "source",
            ])
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        var expected = [oldName]
        if result != nil { expected.append("photo.jpg") }
        if let extra { expected.append(extra.lastPathComponent) }
        #expect(names.sorted() == expected.sorted())
        #expect(try Data(contentsOf: folder.appendingPathComponent(oldName)) == other)
        if let result { #expect(try Data(contentsOf: final) == result) }
    }

    private func temporaryFile() throws -> URL {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        let temporary = try #require(names.first { $0 != oldName })
        #expect(temporary.hasPrefix(".carddrop-"))
        #expect(!names.contains("photo.jpg"))
        return folder.appendingPathComponent(temporary)
    }

    @Test func emptyFile() throws {
        try Data().write(to: source)
        let result = try copyFile(from: source, to: folder, named: "photo.jpg")
        #expect(result.size == 0)
        #expect(result.sha256 == (try sha256(of: source)))
        #expect(
            result.sha256.map { String(format: "%02x", $0) }.joined()
                == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        try checkFiles(original: Data(), result: Data())
    }

    @Test func hashingReportsEachResultWithCumulativeBytes() throws {
        let last = folder.appendingPathComponent(oldName)
        let files = [source, final, last]
        var reports: [(URL, FileHash, Int64)] = []
        try hashFiles(files) { reports.append(($0, $1, $2)) }
        #expect(reports.map(\.0) == files)
        #expect(
            try reports.map(\.1) == [
                .sha256(sha256(of: source)), .unreadable, .sha256(sha256(of: last)),
            ])
        let size = Int64(bytes.count)
        #expect(reports.map(\.2) == [size, size, size + Int64(other.count)])
    }

    @Test func verifiesSeveralChunksAndKeepsDates() throws {
        let modified = Date(timeIntervalSince1970: 1_700_000_000)
        #if os(macOS)
        let created = modified.addingTimeInterval(-3600)
        try FileManager.default.setAttributes([.creationDate: created], ofItemAtPath: source.path)
        #endif
        try FileManager.default.setAttributes(
            [.modificationDate: modified], ofItemAtPath: source.path)
        var copied: [Int64] = []
        var verified: [Int64] = []
        let result = try copyFile(from: source, to: folder, named: "photo.jpg") { phase, done in
            #expect(!FileManager.default.fileExists(atPath: self.final.path))
            switch phase {
            case .copying: copied.append(done)
            case .verifying: verified.append(done)
            }
        }
        #expect(copied == [1_048_576, 2_097_152, Int64(bytes.count)])
        #expect(verified == copied)
        #expect(result.size == bytes.count)
        #expect(
            result.sha256.map { String(format: "%02x", $0) }.joined()
                == "1328edcd15d21e66486bdf9ee2dda9d862bb2fec3b8b6bfb8b970d3e6c16ace4")
        #expect(try sha256(of: final) == result.sha256)
        #expect(result.datesKept)
        let attributes = try FileManager.default.attributesOfItem(atPath: final.path)
        #expect(attributes[.modificationDate] as? Date == modified)
        #if os(macOS)
        #expect(attributes[.creationDate] as? Date == created)
        #endif
        try checkFiles(result: bytes)
    }

    @Test(arguments: [(-1, true), (0, true), (1, false)])
    func twoSecondDateTolerance(extraNanoseconds: Int, kept: Bool) {
        let fields: [WritableKeyPath<stat, timespec>]
        #if os(Linux)
        fields = [\.st_mtim]
        #else
        fields = [\.st_birthtimespec, \.st_mtimespec]
        #endif
        for field in fields {
            var original = stat()
            var copy = stat()
            original[keyPath: field] = timespec(tv_sec: 100, tv_nsec: 500_000_000)
            copy[keyPath: field] = timespec(tv_sec: 102, tv_nsec: 500_000_000 + extraNanoseconds)
            #expect(datesMatch(copy, original) == kept)
            #expect(datesMatch(original, copy) == kept)
        }
    }

    @Test func copyUsesDefaultPermissions() throws {
        let normal = folder.appendingPathComponent("normal")
        try Data().write(to: normal)
        _ = try copyFile(from: source, to: folder, named: "photo.jpg")
        let expected = try FileManager.default.attributesOfItem(atPath: normal.path)
        let actual = try FileManager.default.attributesOfItem(atPath: final.path)
        let permissions = try #require(expected[.posixPermissions] as? Int)
        #expect(actual[.posixPermissions] as? Int == permissions)
    }

    @Test func rejectsPaths() throws {
        for name in ["", ".", "..", "../over", "/absolute", "sub/file", "sub\\file", "a\0b"] {
            #expect(throws: FileNameError.invalidName) {
                try copyFile(from: source, to: folder, named: name)
            }
            try checkFiles()
        }
    }

    @Test func existingName() throws {
        try other.write(to: final)
        #expect(throws: FileCopyError.nameTaken) {
            try copyFile(from: source, to: folder, named: "photo.jpg")
        }
        try checkFiles(result: other)
    }

    @Test func missingFolderIsNotCreated() throws {
        let missing = folder.appendingPathComponent("missing")
        #expect(throws: FileCopyError.destinationError(ENOENT)) {
            try copyFile(from: source, to: missing, named: "photo.jpg")
        }
        try checkFiles()
    }

    @Test(arguments: [false, true])
    func nameTakenDuringCopy(fallback: Bool) throws {
        let copier = FileCopier { operation in
            fallback && operation == .rename ? ENOTSUP : nil
        }
        #expect(throws: FileCopyError.nameTaken) {
            try copier.copy(from: source, to: folder, named: "photo.jpg") { phase, done in
                if phase == .copying && done == 1_048_576 {
                    #expect(throws: Never.self) { try self.other.write(to: self.final) }
                }
            }
        }
        try checkFiles(result: other)
    }

    @Test(arguments: [true, false])
    func sourceChangesSize(grows: Bool) throws {
        let changed = grows ? bytes + other : Data(bytes.prefix(100))
        #expect(throws: FileCopyError.sourceSizeChanged) {
            try copyFile(from: source, to: folder, named: "photo.jpg") { phase, done in
                if phase == .copying && done == 1_048_576 {
                    #expect(throws: Never.self) {
                        let file = try FileHandle(forWritingTo: self.source)
                        if grows {
                            try file.seekToEnd()
                            try file.write(contentsOf: self.other)
                        } else {
                            try file.truncate(atOffset: 100)
                        }
                        try file.close()
                    }
                }
            }
        }
        try checkFiles(original: changed)
    }

    @Test(arguments: [FileCopier.Operation.read, .write])
    func failsAfterFirstChunk(operation: FileCopier.Operation) throws {
        var completed = false
        let copier = FileCopier { step in
            guard completed && step == operation else { return nil }
            return operation == .read ? EIO : ENOSPC
        }
        let error = operation == .read ? FileCopyError.sourceUnreadable : .diskFull
        #expect(throws: error) {
            try copier.copy(from: source, to: folder, named: "photo.jpg") { _, _ in
                completed = true
            }
        }
        try checkFiles()
    }

    @Test func damagedCopyBeforeReadBack() throws {
        #expect(throws: FileCopyError.checksumMismatch) {
            try copyFile(from: source, to: folder, named: "photo.jpg") { phase, done in
                if phase == .copying && done == self.bytes.count {
                    #expect(throws: Never.self) {
                        let temporary = try self.temporaryFile()
                        let handle = try FileHandle(forWritingTo: temporary)
                        try handle.write(contentsOf: self.other)
                        try handle.close()
                    }
                }
            }
        }
        try checkFiles()
    }

    @Test func preservesReplacementAtTemporaryName() throws {
        var replacement: URL?
        #expect(throws: FileCopyError.destinationError(ESTALE)) {
            try copyFile(from: source, to: folder, named: "photo.jpg") { phase, done in
                if phase == .verifying && done == self.bytes.count {
                    #expect(throws: Never.self) {
                        let path = try self.temporaryFile()
                        try FileManager.default.removeItem(at: path)
                        try self.other.write(to: path)
                        replacement = path
                    }
                }
            }
        }
        let path = try #require(replacement)
        #expect(try Data(contentsOf: path) == other)
        try checkFiles(extra: path)
    }

    @Test(arguments: [FileCopyPhase.copying, .verifying])
    func cancelBetweenChunks(phase: FileCopyPhase) async throws {
        let source = source
        let folder = folder
        _ = await Task {
            #expect(throws: FileCopyError.cancelled) {
                try copyFile(from: source, to: folder, named: "photo.jpg") { current, done in
                    if current == phase {
                        #expect(done == 1_048_576)
                        withUnsafeCurrentTask { $0?.cancel() }
                    }
                }
            }
        }.value
        try checkFiles()
    }

    @Test func unsupportedExclusiveRename() throws {
        let copier = FileCopier { $0 == .rename ? ENOTSUP : nil }
        _ = try copier.copy(from: source, to: folder, named: "photo.jpg")
        try checkFiles(result: bytes)
    }

    @Test func fallbackPreservesDanglingSymlink() throws {
        let copier = FileCopier { $0 == .rename ? ENOTSUP : nil }
        try FileManager.default.createSymbolicLink(
            atPath: final.path, withDestinationPath: "absent")
        #expect(throws: FileCopyError.nameTaken) {
            try copier.copy(from: source, to: folder, named: "photo.jpg")
        }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: final.path) == "absent")
        try checkFiles(extra: final)
    }

    @Test func unsupportedDates() throws {
        let copier = FileCopier { $0 == .dates ? ENOTSUP : nil }
        let result = try copier.copy(from: source, to: folder, named: "photo.jpg")
        #expect(!result.datesKept)
        try checkFiles(result: bytes)
    }
}
