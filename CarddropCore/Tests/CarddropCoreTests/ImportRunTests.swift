import Foundation
import Testing

@testable import CarddropCore

final class ImportRunTests: CaptureDetailsReader {
    private let manager = FileManager.default
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString, isDirectory: true)
    private var card: URL { root.appendingPathComponent("card", isDirectory: true) }
    private var destination: URL { root.appendingPathComponent("out", isDirectory: true) }
    private var year: URL { destination.appendingPathComponent("1970", isDirectory: true) }
    private var month: URL { year.appendingPathComponent("January", isDirectory: true) }
    private var day: URL { month.appendingPathComponent("1", isDirectory: true) }
    private var originals: [String: Data] = [:]
    private let modified = Date(timeIntervalSince1970: 1_700_000_000)

    init() throws {
        try manager.createDirectory(at: card, withIntermediateDirectories: true)
        try manager.createDirectory(at: destination, withIntermediateDirectories: false)
    }

    deinit {
        do {
            let names = try manager.contentsOfDirectory(atPath: card.path)
            #expect(Set(names) == Set(originals.keys))
            for (name, data) in originals {
                let url = card.appendingPathComponent(name)
                #expect(try Data(contentsOf: url) == data)
                let attributes = try manager.attributesOfItem(atPath: url.path)
                #expect(attributes[.modificationDate] as? Date == modified)
            }
            let prefix = FileCopier.temporaryPrefix
            for path in try manager.subpathsOfDirectory(atPath: root.path) {
                let url = root.appendingPathComponent(path)
                let name = url.lastPathComponent
                guard name.hasPrefix(prefix),
                    UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
                else { continue }
                let attributes = try manager.attributesOfItem(atPath: url.path)
                #expect(attributes[.type] as? FileAttributeType != .typeRegular)
            }
        } catch {
            Issue.record(error)
        }
        try? manager.removeItem(at: root)
    }

    func captureDetails(for url: URL) -> (time: CaptureTime?, camera: String?) {
        (CaptureTime(seconds: 0), "M")
    }

    private func file(_ name: String, _ text: String, day: Int64 = 1, camera: String? = nil) throws
        -> CardFile
    {
        let url = card.appendingPathComponent(name, isDirectory: false)
        let data = Data(text.utf8)
        try data.write(to: url)
        try manager.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        originals[name] = data
        let time = CaptureTime(seconds: (day - 1) * 86_400)
        return CardFile(
            url: url, size: Int64(data.count), kind: name.hasSuffix(".xmp") ? .xmp : .raw,
            filingTime: time, flagged: false, captureTime: time, camera: camera)
    }

    private func planner(_ files: [CardFile]) throws -> ImportPlanner {
        try ImportPlanner(
            files: files, destination: destination,
            layout: [.year, .subfolder, .monthName, .subfolder, .day], reader: self)
    }

    @Test func copiesInPlanOrderWithCumulativeProgressAndPlannedNames() throws {
        try manager.createDirectory(at: day, withIntermediateDirectories: true)
        let existing = day.appendingPathComponent("A.dng")
        try Data("original".utf8).write(to: existing)
        let files = try [file("A.dng", "raw"), file("A.xmp", "x"), file("B.dng", "bb", day: 2)]
        let plan = try planner(files).plan()
        let next = month.appendingPathComponent("2", isDirectory: true)
        var reports: [(String, Int64)] = []
        let result = runImport(plan) { item, done in
            reports.append((item.name, done))
            if item.folder == self.day {
                #expect(!self.manager.fileExists(atPath: next.path))
            } else {
                #expect(self.manager.fileExists(atPath: self.day.path + "/A-1.dng"))
            }
        }
        #expect(
            reports.map(\.0) == [
                "A-1.xmp", "A-1.xmp", "A-1.xmp", "A-1.dng", "A-1.dng", "A-1.dng",
                "B.dng", "B.dng", "B.dng",
            ])
        #expect(reports.map(\.1) == [0, 1, 2, 2, 5, 8, 8, 10, 12])
        #expect(result.status == .finished)
        #expect(result.flushFailures.isEmpty)
        #expect(result.copiedCount == 3)
        #expect(result.renamedCount == 2)
        #expect(result.failedCount == 0)
        #expect(result.files.map(\.source) == [files[1].url, files[0].url, files[2].url])
        for (item, entry) in zip(plan.files, result.files) {
            let url = item.folder.appendingPathComponent(item.name)
            let hash = try sha256(of: entry.source)
            #expect(try sha256(of: url) == hash)
            #expect(
                entry.outcome
                    == .copied(
                        url: url, sha256: hash, renamed: item.folder == day, datesKept: true))
        }
        #expect(try Data(contentsOf: existing) == Data("original".utf8))
    }

    @Test func copiesOnlyReadyFilesAndReusesBothHashes() throws {
        try manager.createDirectory(at: day, withIntermediateDirectories: true)
        for name in ["C.dng", "D.dng"] {
            try Data("edited".utf8).write(to: day.appendingPathComponent(name))
        }
        let files = try [
            file("A.dng", "a"), file("B.dng", "a"), file("C.dng", "cc", camera: "M"),
            file("D.dng", "ddd", camera: "M"), file("E.dng", "e", day: 2),
            file("F.dng", "f", day: 3_000_000),
        ]
        let planner = try planner(files)
        func plan() throws -> ImportPlan {
            try planner.plan(unselected: [files[4].url], selectedDespiteWarning: [files[3].url])
        }
        let initial = try plan()
        #expect(initial.files[3].action == .copyDespiteWarning)
        let result = runImport(initial)
        #expect(result.copiedCount == 2)
        #expect(result.renamedCount == 1)
        #expect(result.failedCount == 1)
        #expect(result.duplicateCount == 0)
        #expect(result.files[1].outcome == .leftOut(.checking))
        #expect(result.files[2].outcome == .leftOut(.possibleEdit))
        #expect(result.files[4].outcome == .leftOut(.unselected))
        #expect(result.files[5].outcome == .leftOut(.failed(.invalidDate)))
        #expect(!manager.fileExists(atPath: month.path + "/2"))
        for (source, outcome) in result.files {
            if case .copied(let url, let hash, _, _) = outcome {
                planner.record(.sha256(hash), for: source)
                planner.record(.sha256(hash), for: url)
            }
        }
        let pending = try plan()
        #expect(pending.filesToHash == [files[1].url])
        try hashFiles(pending.filesToHash) { url, hash, _ in planner.record(hash, for: url) }
        let repeated = try runImport(plan()) { _, _ in Issue.record("Unexpected copy") }
        #expect(repeated.duplicateCount == 3)
        #expect(repeated.copiedCount == 0)
        #expect(repeated.failedCount == 1)
    }

    @Test func removesOnlyOrdinaryTemporaryFilesBeforeCopying() throws {
        try manager.createDirectory(at: day, withIntermediateDirectories: true)
        let prefix = ".carddrop-"
        let stale = prefix + UUID().uuidString
        let leftovers = [stale, prefix + UUID().uuidString.lowercased()]
        let keep = [
            prefix + "other", stale + ".tmp", "._" + stale, UUID().uuidString,
            prefix + "00000000-0000-0000-0000-00000000000Z",
        ]
        for name in keep + leftovers {
            try Data().write(to: day.appendingPathComponent(name))
        }
        let file = try file("A.dng", "raw")
        let link = day.appendingPathComponent(prefix + UUID().uuidString)
        let directory = day.appendingPathComponent(prefix + UUID().uuidString)
        try manager.createSymbolicLink(at: link, withDestinationURL: file.url)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        let result = try runImport(planner([file]).plan()) { _, done in
            if done > 0 { #expect(!self.manager.fileExists(atPath: self.day.path + "/" + stale)) }
        }
        #expect(result.copiedCount == 1)
        for name in leftovers {
            #expect(!manager.fileExists(atPath: day.appendingPathComponent(name).path))
        }
        for name in keep + ["A.dng"] {
            let path = day.appendingPathComponent(name).path
            let attributes = try manager.attributesOfItem(atPath: path)
            #expect(attributes[.type] as? FileAttributeType == .typeRegular)
        }
        #expect(try manager.destinationOfSymbolicLink(atPath: link.path) == file.url.path)
        let folder = try manager.attributesOfItem(atPath: directory.path)
        #expect(folder[.type] as? FileAttributeType == .typeDirectory)
    }

    @Test func undeletableTemporaryFileDoesNotPreventCopies() throws {
        try manager.createDirectory(at: day, withIntermediateDirectories: true)
        let stale = day.appendingPathComponent(FileCopier.temporaryPrefix + UUID().uuidString)
        try Data().write(to: stale)
        let plan = try planner([file("A.dng", "a"), file("B.dng", "bb")]).plan()
        var attempts: [String] = []
        let runner = ImportRunner(unlinkTemporary: { path in
            attempts.append(path)
            errno = EPERM
            return -1
        })
        let result = runner.run(plan)
        #expect(attempts == [stale.path])
        #expect(result.status == .finished)
        #expect(result.copiedCount == 2)
        #expect(result.failedCount == 0)
        let names = try manager.contentsOfDirectory(atPath: day.path)
        #expect(Set(names) == [stale.lastPathComponent, "A.dng", "B.dng"])
        try manager.removeItem(at: stale)
    }

    @Test func failedSidecarCountsAsDoneAndPhotoStillCopies() throws {
        let plan = try planner([file("A.dng", "raw"), file("A.xmp", "x")]).plan()
        var reads = 0
        let copier = FileCopier { operation in
            if operation == .dates { return ENOTSUP }
            guard operation == .read else { return nil }
            reads += 1
            return reads == 1 ? EIO : nil
        }
        var progress: [Int64] = []
        let result = ImportRunner(copier: copier).run(plan) { _, done in progress.append(done) }
        #expect(result.status == .finished)
        #expect(result.files[0].outcome == .failed(.sourceUnreadable))
        #expect(
            result.files[1].outcome
                == .copied(
                    url: day.appendingPathComponent("A.dng"),
                    sha256: try sha256(of: result.files[1].source),
                    renamed: false, datesKept: false))
        #expect(result.failedCount == 1)
        #expect(result.copiedCount == 1)
        #expect(progress == [0, 2, 2, 5, 8])
        #expect(try manager.contentsOfDirectory(atPath: day.path) == ["A.dng"])
    }

    @Test func takenNameFailsWithoutChoosingAnother() throws {
        let plan = try planner([file("A.dng", "a"), file("B.dng", "bb")]).plan()
        try manager.createDirectory(at: day, withIntermediateDirectories: true)
        let taken = day.appendingPathComponent("A.dng")
        try Data("taken".utf8).write(to: taken)
        let result = runImport(plan)
        #expect(result.status == .finished)
        #expect(result.files[0].outcome == .failed(.nameTaken))
        #expect(result.failedCount == 1)
        #expect(result.copiedCount == 1)
        #expect(result.renamedCount == 0)
        #expect(try Data(contentsOf: taken) == Data("taken".utf8))
        #expect(try manager.contentsOfDirectory(atPath: day.path).sorted() == ["A.dng", "B.dng"])
    }

    @Test func changedSizeAtOpenFinishesProgressWithoutPublishing() throws {
        let current = try file("B.dng", "longer")
        let earlier = CardFile(
            url: current.url, size: 2, kind: .raw, filingTime: current.filingTime, flagged: false)
        let plan = try planner([file("A.dng", ""), earlier]).plan()
        var progress: [Int64] = []
        let result = runImport(plan) { _, done in progress.append(done) }
        #expect(result.status == .finished)
        #expect(result.files[1].outcome == .failed(.sourceSizeChanged))
        #expect(result.failedCount == 1)
        #expect(progress.last == 2 * plan.copySize)
        #expect(try manager.contentsOfDirectory(atPath: day.path) == ["A.dng"])
    }

    @Test func dateFolderReplacedByLinkFailsOnlyThatFolder() throws {
        let plan = try planner([file("A.dng", "a"), file("B.dng", "bb", day: 2)]).plan()
        try manager.createDirectory(at: month, withIntermediateDirectories: true)
        try manager.createSymbolicLink(at: day, withDestinationURL: card)
        var flushed: [URL] = []
        let result = ImportRunner(flushFolder: { flushed.append($0) }).run(plan)
        #expect(result.status == .finished)
        #expect(result.files[0].outcome == .failed(.destinationError(ENOTDIR)))
        #expect(result.copiedCount == 1)
        #expect(Set(flushed) == [month, plan.files[1].folder])
    }

    @Test(arguments: [true, false])
    func missingFolderStopsBeforeCopying(removeDestination: Bool) throws {
        let plan = try planner([file("A.dng", "a"), file("B.dng", "bb")]).plan()
        let folder = removeDestination ? destination : card
        let absent = root.appendingPathComponent("absent", isDirectory: true)
        try manager.moveItem(at: folder, to: absent)
        let result = runImport(plan) { _, _ in Issue.record("Unexpected progress") }
        let reason: ImportResult.StopReason =
            removeDestination ? .missingDestination : .missingCardFolder(card)
        #expect(result.status == .stopped(reason))
        #expect(result.files.map(\.outcome) == [.notAttempted, .notAttempted])
        #expect(!manager.fileExists(atPath: folder.path))
        #expect(!manager.fileExists(atPath: year.path))
        try manager.moveItem(at: absent, to: folder)
    }

    @Test func lostDestinationIsNeverRecreatedAndFlushFailuresAreReported() throws {
        let plan = try planner([
            file("A.dng", "a"), file("B.dng", "bb", day: 2), file("C.dng", "ccc"),
        ]).plan()
        let disconnected = root.appendingPathComponent("disconnected", isDirectory: true)
        let result = runImport(plan) { item, done in
            if item.name == "B.dng", done == 2 {
                #expect(throws: Never.self) {
                    try self.manager.moveItem(at: self.destination, to: disconnected)
                }
            }
        }
        #expect(result.status == .stopped(.missingDestination))
        #expect(result.copiedCount == 1)
        #expect(result.files[2].outcome == .notAttempted)
        #expect(!manager.fileExists(atPath: destination.path))
        #expect(Set(result.flushFailures) == [destination, year, month, day])
        let first = disconnected.appendingPathComponent("1970/January/1/A.dng")
        #expect(try Data(contentsOf: first) == Data("a".utf8))
    }

    @Test func lostCardFolderStopsEvenIfOpenFileFinishes() throws {
        let plan = try planner([file("A.dng", "a"), file("B.dng", "bb")]).plan()
        let disconnected = root.appendingPathComponent("disconnected", isDirectory: true)
        let result = runImport(plan) { _, done in
            if done == 1 {
                #expect(throws: Never.self) {
                    try self.manager.moveItem(at: self.card, to: disconnected)
                }
            }
        }
        try manager.moveItem(at: disconnected, to: card)
        #expect(result.status == .stopped(.missingCardFolder(card)))
        #expect(result.copiedCount == 1)
        #expect(result.files[1].outcome == .notAttempted)
        #expect(try manager.contentsOfDirectory(atPath: day.path) == ["A.dng"])
    }

    @Test func fullDriveStopsAndFlushesEveryChangedFolderDespiteErrors() throws {
        let plan = try planner([
            file("A.dng", "a"), file("B.dng", "bb"), file("C.dng", "ccc", day: 2),
            file("D.dng", "bad", day: 3_000_000),
        ]).plan()
        var writes = 0
        let copier = FileCopier { operation in
            guard operation == .write else { return nil }
            writes += 1
            return writes == 2 ? ENOSPC : nil
        }
        var flushed: [URL] = []
        let runner = ImportRunner(copier: copier) { folder in
            flushed.append(folder)
            if folder == self.day { throw FileCopyError.destinationError(EIO) }
        }
        var progress: [Int64] = []
        let result = runner.run(plan) { _, done in progress.append(done) }
        #expect(result.status == .stopped(.diskFull))
        #expect(result.copiedCount == 1)
        #expect(result.failedCount == 2)
        #expect(result.files[1].outcome == .failed(.diskFull))
        #expect(result.files[2].outcome == .notAttempted)
        #expect(result.files[3].outcome == .leftOut(.failed(.invalidDate)))
        #expect(progress.last == 6)
        #expect(try manager.contentsOfDirectory(atPath: day.path) == ["A.dng"])
        #expect(!manager.fileExists(atPath: month.path + "/2"))
        #expect(flushed == [day, month, year, destination])
        #expect(result.flushFailures == [day])
    }

    @Test func cancellationDuringFinalRenameLeavesImportFinished() async throws {
        let plan = try planner([file("A.dng", "a")]).plan()
        let result = await Task {
            let copier = FileCopier { operation in
                if operation == .rename { withUnsafeCurrentTask { $0?.cancel() } }
                return nil
            }
            return ImportRunner(copier: copier).run(plan)
        }.value
        #expect(result.status == .finished)
        #expect(result.copiedCount == 1)
    }

    @Test func cancellationAfterWriteFailureKeepsDiskFullReason() async throws {
        let plan = try planner([file("A.dng", "a"), file("B.dng", "bb")]).plan()
        let result = await Task {
            let copier = FileCopier { $0 == .write ? ENOSPC : nil }
            return ImportRunner(copier: copier).run(plan) { _, done in
                if done > 0 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }.value
        #expect(result.status == .stopped(.diskFull))
        #expect(result.files.map(\.outcome) == [.failed(.diskFull), .notAttempted])
    }

    @Test func cancelledDuringVerificationThenReplannedCopiesOnlyMissingFiles() async throws {
        let files = try [file("A.dng", "a"), file("B.dng", "bb"), file("C.dng", "ccc", day: 2)]
        let plan = try planner(files).plan()
        let (stopped, flushed) = await Task {
            var folders: [URL] = []
            let runner = ImportRunner(flushFolder: { folders.append($0) })
            let result = runner.run(plan) { _, done in
                if done == 6 { withUnsafeCurrentTask { $0?.cancel() } }
            }
            return (result, folders)
        }.value
        #expect(stopped.status == .cancelled)
        #expect(stopped.copiedCount == 1)
        #expect(stopped.failedCount == 0)
        #expect(stopped.files[1].outcome == .notAttempted)
        #expect(stopped.files[2].outcome == .notAttempted)
        #expect(flushed == [day, month, year, destination])
        #expect(try manager.contentsOfDirectory(atPath: day.path) == ["A.dng"])
        #expect(!manager.fileExists(atPath: month.path + "/2"))

        let fresh = try planner(files)
        try hashFiles(fresh.plan().filesToHash) { url, hash, _ in fresh.record(hash, for: url) }
        var copied = Set<String>()
        let result = try runImport(fresh.plan()) { item, _ in copied.insert(item.name) }
        #expect(result.status == .finished)
        #expect(result.files[0].outcome == .leftOut(.skipDuplicate))
        #expect(result.copiedCount == 2)
        #expect(result.duplicateCount == 1)
        #expect(copied == ["B.dng", "C.dng"])
        for item in plan.files {
            let copy = item.folder.appendingPathComponent(item.name)
            #expect(try Data(contentsOf: copy) == originals[item.name])
        }
    }
}
