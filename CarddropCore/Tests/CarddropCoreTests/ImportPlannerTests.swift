import CarddropCore
import Foundation
import Testing

private let recorded = CaptureTime(seconds: 123)

extension ImportPlanner {
    fileprivate func checkedPlan(
        unselected: Set<URL> = [], selectedDespiteWarning: Set<URL> = []
    ) throws -> ImportPlan {
        var checked = Set<URL>()
        while true {
            let plan = try plan(
                unselected: unselected, selectedDespiteWarning: selectedDespiteWarning)
            if plan.filesToHash.isEmpty {
                #expect(plan.checkingCount == 0)
                return plan
            }
            for url in plan.filesToHash { try #require(checked.insert(url).inserted) }
            try hashFiles(plan.filesToHash) { url, result, _ in record(result, for: url) }
        }
    }
}

final class ImportPlannerTests: CaptureDetailsReader {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString, isDirectory: true)
    private var card: URL { root.appendingPathComponent("card", isDirectory: true) }
    private var destination: URL { root.appendingPathComponent("out", isDirectory: true) }
    private var day: URL { destination.appendingPathComponent("1", isDirectory: true) }
    private let manager = FileManager.default
    private var reads: [URL] = []
    private var readError: (any Error)?

    deinit {
        try? manager.removeItem(at: root)
    }

    func captureDetails(for url: URL) throws -> (time: CaptureTime?, camera: String?) {
        reads.append(url)
        if let readError { throw readError }
        return (recorded, "M")
    }

    @discardableResult
    private func write(_ url: URL, _ text: String) throws -> URL {
        try manager.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func file(
        _ path: String, _ kind: CardFile.Kind = .raw, text: String? = nil, day: Int64 = 1,
        flagged: Bool = false, capture: CaptureTime? = nil, camera: String? = nil
    ) throws -> CardFile {
        let bytes = text ?? path
        let url = try write(card.appendingPathComponent(path, isDirectory: false), bytes)
        return CardFile(
            url: url, size: Int64(bytes.utf8.count), kind: kind,
            filingTime: CaptureTime(seconds: (day - 1) * 86_400), flagged: flagged,
            captureTime: capture, camera: camera)
    }

    private func planner(_ files: [CardFile], layout: [FolderPathPart] = [.day]) throws
        -> ImportPlanner
    {
        try ImportPlanner(files: files, destination: destination, layout: layout, reader: self)
    }

    @Test(arguments: [
        (false, false, false, 1), (true, false, false, 2),
        (true, true, false, 3), (true, true, true, 1),
    ])
    func setUsesOneDateAndFlag(raw: Bool, photo: Bool, video: Bool, expected: Int) throws {
        let files = try [
            file("a.DNG.xmp", .xmp, day: 4), file("A.MOV", .video, day: 3, flagged: video),
            file("a.jpg", .photo, day: 2, flagged: photo), file("A.dng", day: 1, flagged: raw),
        ]
        let plan = try planner(files, layout: [.year, .subfolder, .monthName, .subfolder, .day])
            .checkedPlan()
        #expect(plan.files.map(\.name) == ["a.DNG.xmp", "A.dng", "a.jpg", "A.MOV"])
        for item in plan.files {
            #expect(item.folder.path == destination.path + "/1970/January/\(expected)")
            #expect(item.flagged == (raw && photo && video))
        }
        #expect(plan.copyCount == 4)
        #expect(plan.copySize == files.reduce(0) { $0 + $1.size })
        #expect(!manager.fileExists(atPath: destination.path))
    }

    @Test func invalidFilingDateFailsOnlyItsSet() throws {
        let files = try [
            file("A.dng"), file("B.dng", day: 3_000_000), file("B.xmp", .xmp),
            file("B.jpg", .photo), file("C.mov", .video, text: "clip"),
        ]
        var reports: [[ImportAction]] = []
        let plan = try planner(files).plan { reports.append($0.map(\.action)) }
        let failed = ImportAction.failed(.invalidDate)
        #expect(reports == [[.copy], [failed, failed, failed], [.copy]])
        #expect(plan.files.map(\.name) == ["A.dng", "B.xmp", "B.dng", "B.jpg", "C.mov"])
        #expect(plan.copyCount == 2)
        #expect(plan.copySize == files[0].size + files[4].size)
        #expect(!manager.fileExists(atPath: destination.path))
    }

    @Test func invalidLayoutStillStopsPlanning() throws {
        for day in [Int64(1), 3_000_000] {
            let source = try file("A.dng", day: day)
            #expect(throws: FolderPathError.invalidLayout) {
                try planner([source], layout: [.day, .subfolder])
            }
        }
    }

    @Test func firstOfEachKindAndSidecarOwners() throws {
        let files = try [
            file("A.xmp", .xmp), file("a.CR3", day: 2), file("A.DNG", day: 3),
            file("A.DNG.xmp", .xmp), file("a.jpg", .photo), file("A.JPG.XMP", .xmp),
            file("b.xmp", .xmp), file("B.MOV", .video), file("b.JPG", .photo),
            file("C.XMP", .xmp), file("c.mov", .video), file("d.xmp", .xmp, day: 4, flagged: true),
        ]
        var sets: [[String]] = []
        let plan = try planner(files).plan { sets.append($0.map(\.name)) }
        #expect(
            sets == [
                ["A.xmp", "a.CR3", "A.DNG.xmp", "A.DNG", "A.JPG.XMP", "a.jpg"],
                ["b.xmp", "b.JPG", "B.MOV"], ["C.XMP", "c.mov"], ["d.xmp"],
            ])
        #expect(plan.files.first?.folder.lastPathComponent == "2")
        #expect(plan.files.last?.folder.lastPathComponent == "4")
        #expect(plan.files.last?.flagged == true)
    }

    @Test func sidecarClashRenamesOnlyImportedMembers() throws {
        let files = try [
            file("a.v2.CR3"), file("A.v2.JPG", .photo), file("a.v2.cr3.XMP", .xmp),
            file("A.v2.xmp", .xmp),
        ]
        try write(day.appendingPathComponent("A.v2.CR3.xmp"), "edited")
        try write(day.appendingPathComponent("A.v2-1.jpg"), "taken")
        try write(day.appendingPathComponent("a.v2-2.xmp"), "taken")
        let planner = try planner(files)
        let plan = try planner.checkedPlan()
        #expect(
            plan.files.map(\.name) == [
                "a.v2-3.cr3.XMP", "A.v2-3.xmp", "a.v2-3.CR3", "A.v2-3.JPG",
            ])
        #expect(plan.files.allSatisfy { $0.action == .copyWithNewName })
        let changed = try planner.checkedPlan(unselected: [files[1].url])
        #expect(
            changed.files.map(\.name) == [
                "a.v2-1.cr3.XMP", "A.v2-1.xmp", "a.v2-1.CR3", "A.v2.JPG",
            ])
        #expect(changed.files.last?.action == .unselected)
        #expect(changed.copyCount == 3)
        #expect(reads.isEmpty)
    }

    @Test func jpegClashKeepsIdenticalSidecarWithRenamedRaw() throws {
        let files = try [file("A.DNG"), file("A.JPG", .photo), file("A.xmp", .xmp)]
        try write(day.appendingPathComponent("A.JPG"), "different")
        try write(day.appendingPathComponent("A.xmp"), "A.xmp")
        let planner = try planner(files)
        let plan = try planner.checkedPlan()
        #expect(plan.files.map(\.name) == ["A-1.xmp", "A-1.DNG", "A-1.JPG"])
        #expect(plan.files.allSatisfy { $0.action == .copyWithNewName })
        #expect(plan.copyCount == 3)
        let changed = try planner.checkedPlan(unselected: [files[0].url])
        #expect(changed.files.map(\.action) == [.unselected, .unselected, .copyWithNewName])
    }

    @Test func secondSidecarForcesSuffixFreeForBothSidecars() throws {
        let files = try [file("A.DNG"), file("A.xmp", .xmp), file("A.DNG.xmp", .xmp)]
        try write(day.appendingPathComponent("A.xmp"), "A.xmp")
        try write(day.appendingPathComponent("A.DNG.xmp"), "edited")
        try write(day.appendingPathComponent("A-1.xmp"), "taken")
        let plan = try planner(files).checkedPlan()
        #expect(plan.files.map(\.name) == ["A-2.xmp", "A-2.DNG.xmp", "A-2.DNG"])
        #expect(plan.files.allSatisfy { $0.action == .copyWithNewName })
        #expect(plan.copySize == files.reduce(0) { $0 + $1.size })
    }

    @Test func unselectedMediaTakesNoNameAndItsSidecarsStayWithIt() throws {
        let files = try [
            file("one/A.DNG"), file("one/A.xmp", .xmp), file("one/A.JPG", .photo),
            file("one/a.jpg.xmp", .xmp), file("two/A.DNG"),
        ]
        let plan = try planner(files).checkedPlan(unselected: [files[0].url])
        #expect(plan.files.map(\.action) == [.unselected, .unselected, .copy, .copy, .copy])
        #expect(plan.files.map(\.name) == ["A.xmp", "A.DNG", "a.jpg.xmp", "A.JPG", "A.DNG"])
        #expect(plan.copyCount == 3)
    }

    @Test func twoCardFoldersAndCamerasShareNamesAndContentWithinOneDay() throws {
        let files = try [
            file("one/A.DNG", text: "first", capture: recorded, camera: "M"),
            file("two/a.dng", text: "other", capture: recorded, camera: "SL"),
            file("two/A.JPG", .photo), file("two/A.XMP", .xmp),
            file("three/a-1.DNG", text: "third", capture: recorded, camera: "SL"),
            file("four/B.DNG", text: "other"), file("five/A.DNG", text: "first", day: 2),
        ]
        let plan = try planner(files).checkedPlan()
        #expect(
            plan.files.map(\.name) == [
                "A.DNG", "A-1.XMP", "a-1.dng", "A-1.JPG", "a-1.DNG", "B.DNG", "A.DNG",
            ])
        #expect(
            plan.files.map(\.action) == [
                .copy, .copyWithNewName, .copyWithNewName, .copyWithNewName,
                .possibleEdit, .skipDuplicate, .copy,
            ])
        #expect(plan.copyCount == 5)
        #expect(reads.isEmpty)
    }

    @Test func warningUsesRecordedTimeAndCameraAndSelectionReplansNames() throws {
        let existing = try write(day.appendingPathComponent("a.DNG"), "edited")
        let other = try write(day.appendingPathComponent("other"), "unrelated")
        let files = try [
            file("one/A.dng", text: "camera", capture: recorded, camera: "M"),
            file("one/A.xmp", .xmp), file("two/A.dng", capture: recorded, camera: "SL"),
            file("three/A.dng", capture: nil, camera: "M"),
        ]
        let planner = try planner(files)
        let plan = try planner.checkedPlan()
        #expect(
            plan.files.map(\.action) == [
                .possibleEdit, .possibleEdit, .copyWithNewName, .copyWithNewName,
            ])
        #expect(plan.files.map(\.name) == ["A.xmp", "A.dng", "A-1.dng", "A-2.dng"])
        let selected = try planner.checkedPlan(selectedDespiteWarning: [files[0].url])
        #expect(selected.files.map(\.name) == ["A-1.xmp", "A-1.dng", "A-2.dng", "A-3.dng"])
        #expect(selected.files[1].action == .copyDespiteWarning)
        #expect(selected.copyCount == 4)
        #expect(Set(reads) == [existing, other])
        #expect(reads.count == 2)
    }

    @Test func exactDuplicatesOverrideSelectionAndAttachedSidecarsFollowMedia() throws {
        let files = try [
            file("A.DNG", text: "same"), file("A.xmp", .xmp),
            file("B.DNG", text: "new"), file("B.xmp", .xmp, text: "xml"),
            file("C.xmp", .xmp, text: "xml"), file("D.dng", text: "another"),
            file("D.dng.xmp", .xmp, text: "sidecar"),
            file("E.DNG"), file("E.XMP", .xmp, text: "sidecar"),
        ]
        try write(day.appendingPathComponent("A.DNG"), "same")
        try write(day.appendingPathComponent("other.xmp"), "xml")
        try write(day.appendingPathComponent("D.DNG"), "different")
        try write(day.appendingPathComponent("D.dng.xmp"), "sidecar")
        try write(day.appendingPathComponent("E.XMP"), "sidecar")
        let plan = try planner(files).checkedPlan(selectedDespiteWarning: Set(files.map(\.url)))
        #expect(
            plan.files.map(\.action) == [
                .skipDuplicate, .skipDuplicate, .copy, .copy, .skipDuplicate,
                .copyWithNewName, .copyWithNewName, .skipDuplicate, .copy,
            ])
        #expect(plan.files[5].name == "D-1.dng.xmp")
        #expect(plan.copyCount == 5)
        #expect(plan.copySize == 25)
        #expect(
            reads.map(\.lastPathComponent).sorted() == [
                "A.DNG", "D.DNG", "D.dng.xmp", "E.XMP", "other.xmp",
            ])
    }

    @Test func identicalMediaWithinOneSetIsCopiedOnce() throws {
        let files = try [
            file("A.dng", text: "same"), file("A.jpg", .photo, text: "same"),
            file("A.jpg.xmp", .xmp), file("A.mov", .video, text: "clip"),
        ]
        let plan = try planner(files).checkedPlan()
        #expect(plan.files.map(\.action) == [.copy, .skipDuplicate, .skipDuplicate, .copy])
        #expect(plan.copySize == 8)
    }

    @Test func immediateOrdinaryFilesOnlyAndReservedNames() throws {
        let files = try [
            file("A.DNG", text: "abc"), file("A.JPG", .photo, text: "1234"), file("._A.DNG"),
        ]
        let parent = try write(destination.appendingPathComponent("A.DNG"), "abc")
        try write(day.appendingPathComponent("A.JPG/inner"), "1234")
        try write(day.appendingPathComponent("._A.DNG"), "abc")
        try write(day.appendingPathComponent(".hidden"), "1234")
        try manager.createSymbolicLink(
            at: day.appendingPathComponent("a.dng"), withDestinationURL: parent)
        try manager.createSymbolicLink(
            atPath: day.appendingPathComponent("A-1.DNG").path, withDestinationPath: "absent")
        let planner = try planner(files)
        let plan = try planner.plan()
        #expect(plan.filesToHash.isEmpty)
        #expect(plan.files.map(\.name) == ["A-2.DNG", "A-2.JPG"])
        #expect(plan.files.allSatisfy { $0.action == .copyWithNewName })
        #expect(reads.isEmpty)
    }

    @Test(arguments: [(CaptureTime(seconds: 124), "M"), (recorded, "SL")])
    func differentCapturesAvoidAllHashes(time: CaptureTime, camera: String) throws {
        let files = try [
            file("one/A.dng", text: "aaa", capture: recorded, camera: "M"),
            file("one/A.jpg", .photo, text: "bbb", capture: time, camera: camera),
            file("one/B.dng", text: "1111", capture: recorded, camera: "M"),
            file("two/B.dng", text: "2222", capture: time, camera: camera),
            file("C.dng", text: "33333", capture: time, camera: camera),
            file("D.dng", text: "444444", capture: time, camera: camera),
        ]
        let other = try write(day.appendingPathComponent("other"), "55555")
        let clash = try write(day.appendingPathComponent("D.dng"), "666666")
        let planner = try planner(files)
        let plan = try planner.plan()
        #expect(plan.filesToHash.isEmpty)
        #expect(
            plan.files.map(\.action) == [
                .copy, .copy, .copy, .copyWithNewName, .copy, .copyWithNewName,
            ])
        #expect(try planner.plan(unselected: [files[0].url]).filesToHash.isEmpty)
        #expect(reads == [other, clash])
    }

    @Test func missingCaptureDetailsStillRequireHashes() throws {
        let existing = try write(day.appendingPathComponent("other"), "same")
        let files = try [
            file("A.dng", text: "same", capture: CaptureTime(seconds: 124)),
            file("B.dng", text: "abc", capture: recorded, camera: "M"),
            file("C.dng", text: "abc", camera: "SL"),
            file("D.dng", text: "xyz", capture: recorded, camera: "SL"),
        ]
        let planner = try planner(files)
        let requested = try planner.plan().filesToHash
        #expect(Set(requested) == [existing, files[0].url, files[1].url, files[2].url])
        #expect(requested.count == 4)
        for _ in 1...2 {
            let plan = try planner.checkedPlan()
            #expect(plan.files.map(\.action) == [.skipDuplicate, .copy, .skipDuplicate, .copy])
        }
        #expect(reads == [existing])
        #expect(try planner.plan().filesToHash.isEmpty)
    }

    @Test func missingDestinationDetailsAreCachedAcrossPlans() throws {
        let existing = try write(day.appendingPathComponent("other"), "same")
        let source = try file("A.dng", text: "same", capture: recorded, camera: "M")
        readError = CocoaError(.fileReadNoPermission)
        let planner = try planner([source])
        for _ in 1...2 {
            #expect(try planner.checkedPlan().files.first?.action == .skipDuplicate)
        }
        #expect(reads == [existing])
    }

    @Test func hashFilterUsesSharedTimePrecisionForEachPair() throws {
        let first = CaptureTime(seconds: 123, nanoseconds: 1)
        let second = CaptureTime(seconds: 123, nanoseconds: 2)
        let files = try [
            file("A.dng", text: "raw", capture: first, camera: "M"),
            file("A.jpg", .photo, text: "jpg", capture: second, camera: "M"),
            file("A.mov", .video, text: "mov", capture: recorded, camera: "M"),
        ]
        let planner = try planner(files)
        for file in files { planner.record(.sha256(Data([1])), for: file.url) }
        let plan = try planner.plan()
        #expect(plan.files.map(\.action) == [.copy, .copy, .skipDuplicate])
    }

    @Test func hashOnceAcrossSetsAndChoiceChanges() throws {
        let existing = try write(day.appendingPathComponent("a.dng"), "111")
        let files = try [
            file("A.DNG", text: "222", capture: recorded, camera: "M"),
            file("B.DNG", text: "222"), file("C.DNG", text: "111"), file("D.DNG", text: "44"),
        ]
        let planner = try planner(files)
        let hashed = try planner.plan().filesToHash
        let first = try planner.checkedPlan()
        #expect(first.files.map(\.action) == [.possibleEdit, .copy, .skipDuplicate, .copy])
        let selected = try planner.plan(selectedDespiteWarning: [files[0].url, files[2].url])
        #expect(
            selected.files.map(\.action) == [
                .copyDespiteWarning, .skipDuplicate, .skipDuplicate, .copy,
            ])
        let changed = try planner.plan(unselected: [files[0].url])
        #expect(changed.files.map(\.action) == [.unselected, .copy, .skipDuplicate, .copy])
        #expect(hashed.count == 4)
        #expect(Set(hashed) == Set([existing] + files.prefix(3).map(\.url)))
        #expect(reads == [existing])
    }

    @Test func readErrorsAreLocalAndFailedHashesAreRemembered() throws {
        let unreadable = try write(day.appendingPathComponent("A.DNG"), "abc")
        let files = try [
            file("A.DNG", text: "abc", capture: recorded, camera: "M"),
            file("B.DNG", text: "def"), file("B.xmp", .xmp),
            file("C.DNG", text: "def"), file("missing"), file("D.DNG", text: "12345"),
        ]
        try manager.removeItem(at: files[4].url)
        let planner = try planner(files)
        let requested = try planner.plan().filesToHash
        #expect(requested.contains(unreadable))
        #expect(requested.contains(files[1].url))
        planner.record(.unreadable, for: unreadable)
        planner.record(.unreadable, for: files[1].url)
        for _ in 1...2 {
            let plan = try planner.checkedPlan()
            #expect(
                plan.files.map(\.action) == [
                    .copyWithNewName, .failed(.unreadableCardFile), .failed(.unreadableCardFile),
                    .copy, .failed(.unreadableCardFile), .copy,
                ])
            #expect(plan.copyCount == 3)
            #expect(plan.copySize == 11)
        }
        #expect(try planner.plan().filesToHash.isEmpty)
    }

    @Test func planningUsesOnlySuppliedHashes() throws {
        let source = try file("A.dng", text: "same")
        let existing = try write(day.appendingPathComponent("other"), "same")
        let planner = try planner([source])
        for _ in 1...2 {
            let plan = try planner.plan()
            #expect(plan.files.first?.action == .checking)
            #expect(plan.filesToHash == [source.url, existing])
        }
        planner.record(.sha256(Data([1])), for: source.url)
        #expect(try planner.plan().filesToHash == [existing])
        planner.record(.sha256(Data([2])), for: existing)
        #expect(try planner.plan().files.first?.action == .copy)
        #expect(reads == [existing])
    }

    @Test func knownMatchNeedsNoOtherCandidates() throws {
        let source = try file("A.dng", text: "same")
        try write(day.appendingPathComponent("one"), "same")
        try write(day.appendingPathComponent("two"), "same")
        let planner = try planner([source])
        let requested = try planner.plan().filesToHash
        try #require(requested.count == 3)
        let hash = try sha256(of: source.url)
        planner.record(.sha256(hash), for: source.url)
        planner.record(.sha256(hash), for: requested[2])
        let plan = try planner.plan()
        #expect(plan.filesToHash.isEmpty)
        #expect(plan.files.first?.action == .skipDuplicate)
    }

    @Test func waitingSetTakesNoNamesOrSpace() throws {
        let files = try [
            file("one/A.dng", text: "raw"), file("one/A.xmp", .xmp, text: "x"),
            file("one/A.jpg", .photo, text: "jpeg"), file("two/A.dng", text: "ok"),
        ]
        let existing = try write(day.appendingPathComponent("old"), "jpeg")
        let planner = try planner(files)
        var reports: [[ImportAction]] = []
        let plan = try planner.plan { reports.append($0.map(\.action)) }
        #expect(reports == [[.checking, .checking, .checking], [.copy]])
        #expect(plan.files.last?.name == "A.dng")
        #expect(plan.checkingCount == 3)
        #expect(plan.copyCount == 1)
        #expect(plan.copySize == 2)
        #expect(plan.filesToHash == [files[2].url, existing])
        let changed = try planner.plan(unselected: [files[2].url])
        #expect(changed.filesToHash.isEmpty)
        #expect(changed.checkingCount == 0)
        #expect(changed.files.map(\.action) == [.copy, .copy, .unselected, .copyWithNewName])
    }

    @Test func checksSmallestSetsFirstAndRequestsSharedFilesOnce() throws {
        let video = try file("clip.mov", .video, text: "1234567890")
        let raw = try file("A.dng", text: "1234")
        let jpeg = try file("A.jpg", .photo, text: "123")
        let first = try file("B.dng", text: "12345")
        let second = try file("C.dng", text: "54321")
        let oldVideo = try write(day.appendingPathComponent("movie"), "1234567890")
        let oldRaw = try write(day.appendingPathComponent("raw"), "1234")
        let oldJPEG = try write(day.appendingPathComponent("jpeg"), "123")
        let shared = try write(day.appendingPathComponent("shared"), "12345")
        let planner = try planner([video, raw, jpeg, first, second])
        let plan = try planner.plan()
        #expect(plan.files.first?.file.url == video.url)
        #expect(
            plan.filesToHash == [
                first.url, shared, second.url, raw.url, oldRaw, jpeg.url, oldJPEG,
                video.url, oldVideo,
            ])
        planner.record(.sha256(try sha256(of: video.url)), for: video.url)
        #expect(try planner.plan().filesToHash.first == oldVideo)
    }

    @Test(arguments: [
        [0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0],
    ])
    func resultOrderDoesNotChangeThePlan(order: [Int]) throws {
        let files = try [file("one/A.dng", text: "new"), file("two/A.dng", text: "new")]
        let old = try write(day.appendingPathComponent("A.dng"), "old")
        let urls = [files[0].url, files[1].url, old]
        let planner = try planner(files)
        var plan = try planner.plan()
        #expect(Set(plan.filesToHash) == Set(urls))
        for index in order {
            let url = urls[index]
            planner.record(.sha256(try sha256(of: url)), for: url)
            plan = try planner.plan()
            #expect(!plan.filesToHash.contains(url))
        }
        #expect(plan.filesToHash.isEmpty)
        #expect(plan.checkingCount == 0)
        #expect(plan.files.map(\.action) == [.copyWithNewName, .skipDuplicate])
        #expect(plan.files.map(\.name) == ["A-1.dng", "A.dng"])
        #expect(plan.copyCount == 1)
        #expect(plan.copySize == 3)
    }

    @Test func verifiedCopySuppliesBothHashes() throws {
        let source = try file("A.dng", text: "raw")
        let other = try file("B.dng", text: "raw")
        let planner = try planner([source, other])
        let initial = try planner.plan()
        #expect(initial.files.map(\.action) == [.copy, .checking])
        try manager.createDirectory(at: day, withIntermediateDirectories: true)
        let copy = try copyFile(from: source.url, to: day, named: "A.dng")
        planner.record(.sha256(copy.sha256), for: source.url)
        planner.record(.sha256(copy.sha256), for: day.appendingPathComponent("A.dng"))
        let changed = try planner.plan()
        #expect(changed.files.map(\.action) == [.skipDuplicate, .checking])
        #expect(changed.filesToHash == [other.url])
        #expect(try planner.checkedPlan().files.map(\.action) == [.skipDuplicate, .skipDuplicate])
    }

    @Test func onlyTheLaterSetWaitsForACardComparison() throws {
        let files = try [file("one/A.dng", text: "123"), file("two/A.dng", text: "456")]
        let planner = try planner(files)
        let initial = try planner.plan()
        #expect(initial.files.map(\.action) == [.copy, .checking])
        #expect(initial.checkingCount == 1)
        #expect(Set(initial.filesToHash) == Set(files.map(\.url)))
        planner.record(.unreadable, for: files[0].url)
        var actions: [ImportAction] = []
        let plan = try planner.plan { actions += $0.map(\.action) }
        #expect(actions == [.failed(.unreadableCardFile), .copy])
        #expect(plan.files.last?.name == "A.dng")
        #expect(plan.copyCount == 1)
        let changed = try planner.plan(unselected: [files[1].url])
        #expect(changed.files.map(\.action) == [.failed(.unreadableCardFile), .unselected])
    }

    @Test func blockedDateFolderFailsOnlyItsFiles() throws {
        let blocked = try write(
            destination.appendingPathComponent("1", isDirectory: false), "occupied")
        let files = try [file("A.dng"), file("A.xmp", .xmp), file("B.dng"), file("C.dng", day: 2)]
        let plan = try planner(files).plan()
        #expect(
            plan.files.map(\.action) == [
                .failed(.unreadableFolder), .failed(.unreadableFolder), .failed(.unreadableFolder),
                .copy,
            ])
        #expect(plan.copyCount == 1)
        #expect(try Data(contentsOf: blocked) == Data("occupied".utf8))
    }

    @Test func invalidNamesFailWithoutReservingNamesOrStoppingThePlan() throws {
        let long = String(repeating: "A", count: 250) + ".DNG"
        try write(day.appendingPathComponent(long), "taken")
        let files = try [file(long), file("B.jpg", .photo)]
        let plan = try planner(files).checkedPlan()
        #expect(plan.files.map(\.action) == [.failed(.invalidName), .copy])
        #expect(plan.copyCount == 1)
    }

    @Test func unreadableDirectoryIsNotEmpty() throws {
        try manager.createDirectory(at: day, withIntermediateDirectories: true)
        try manager.setAttributes([.posixPermissions: 0], ofItemAtPath: day.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: day.path) }
        guard !manager.isReadableFile(atPath: day.path) else { return }
        let plan = try planner([file("A.dng")]).plan()
        #expect(plan.files.first?.action == .failed(.unreadableFolder))
        #expect(plan.copyCount == 0)
    }

    @Test func missingCaptureDetailsAndCancellationAreDistinct() throws {
        try write(day.appendingPathComponent("A.dng"), "edited")
        let planner = try planner([file("A.dng", capture: recorded, camera: "M")])
        readError = CancellationError()
        #expect(throws: CancellationError.self) {
            try planner.plan { _ in Issue.record("Cancelled set reported") }
        }
        readError = CocoaError(.fileReadNoPermission)
        let plan = try planner.plan()
        #expect(plan.files.first?.action == .copyWithNewName)
        #expect(plan.files.first?.name == "A-1.dng")
    }

    @Test func reportsEachSetBeforeCheckingTheNext() throws {
        let existing = try write(day.appendingPathComponent("old"), "abc")
        let files = try [file("A.DNG"), file("B.DNG", text: "abc"), file("A.xmp", .xmp)]
        let planner = try planner(files)
        var reported: [[String]] = []
        let plan = try planner.plan {
            if reported.isEmpty { #expect(reads.isEmpty) }
            reported.append($0.map(\.name))
        }
        #expect(reported == [["A.xmp", "A.DNG"], ["B.DNG"]])
        #expect(reads == [existing])
        #expect(plan.files.last?.action == .checking)
        #expect(try planner.checkedPlan().files.last?.action == .skipDuplicate)
    }

    @Test(arguments: [true, false])
    func cancellingKeepsReportedResults(cardFirst: Bool) async throws {
        let existing = try write(day.appendingPathComponent("old"), "abc")
        let source = try file("A.DNG", text: "abc")
        let planner = try planner([source])
        let urls = cardFirst ? [source.url, existing] : [existing, source.url]
        let reported = await Task {
            var results: [(URL, FileHash)] = []
            #expect(throws: CancellationError.self) {
                try hashFiles(urls) { url, result, _ in
                    results.append((url, result))
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
            return results
        }.value
        #expect(reported.map(\.0) == [urls[0]])
        for (url, result) in reported { planner.record(result, for: url) }
        #expect(try planner.plan().filesToHash == [urls[1]])
        #expect(try planner.checkedPlan().files.first?.action == .skipDuplicate)
    }

    @Test func taskCancellationStopsAfterReportedSet() async throws {
        let files = try [file("A.dng"), file("B.dng")]
        let destination = destination
        try await Task {
            let planner = try ImportPlanner(
                files: files, destination: destination, layout: [.day], reader: ImportPlannerTests()
            )
            var reports = 0
            #expect(throws: CancellationError.self) {
                try planner.plan { _ in
                    reports += 1
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
            #expect(reports == 1)
        }.value
    }

    @Test func planningPreservesBothTrees() throws {
        let files = try [
            file("one/A.dng"), file("one/A.xmp", .xmp), file("two/B.jpg", .photo, day: 2),
        ]
        try write(day.appendingPathComponent("a.dng"), "different")
        try write(day.appendingPathComponent("subfolder/keep"), "original")
        struct Entry: Equatable {
            let contents: Data?
            let modified: Date?
        }
        func snapshot() throws -> [String: Entry] {
            var tree: [String: Entry] = [:]
            for path in try manager.subpathsOfDirectory(atPath: root.path) {
                let url = root.appendingPathComponent(path)
                let info = try url.resourceValues(forKeys: [
                    .isDirectoryKey, .contentModificationDateKey,
                ])
                tree[path] = Entry(
                    contents: info.isDirectory == true ? nil : try Data(contentsOf: url),
                    modified: info.contentModificationDate)
            }
            return tree
        }
        let before = try snapshot()
        let planner = try planner(files)
        #expect(try planner.checkedPlan().copyCount == 3)
        #expect(try planner.plan(unselected: [files[0].url]).copyCount == 1)
        #expect(try snapshot() == before)
    }
}
