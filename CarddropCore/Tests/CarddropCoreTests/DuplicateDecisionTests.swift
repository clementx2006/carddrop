import CarddropCore
import Testing

extension DestinationFolder {
    fileprivate func decisionWithoutHashing(
        for file: FileDetails, photoDecision: DuplicateDecision? = nil
    ) -> DuplicateDecision {
        decision(
            for: file, photoDecision: photoDecision,
            cardHash: {
                Issue.record("Unexpected card hash for \(file.name)")
                return "card"
            },
            destinationHash: { existing in
                Issue.record("Unexpected destination hash for \(existing.name)")
                return "destination"
            })
    }
}

private let capture = CaptureTime(seconds: 123, nanoseconds: 456)
private let photo = FileDetails(name: "A.DNG", size: 10, captureTime: capture, camera: "M")
private let xmp = FileDetails(name: "A.xmp", size: 50, captureTime: capture, camera: "M")

@Test func sameContentWinsOverNameAndCaptureMatches() {
    let folder = DestinationFolder(files: [
        photo,
        FileDetails(name: "small", size: 9),
        FileDetails(name: "renamed", size: 10),
        FileDetails(name: "later", size: 10),
    ])
    var cardRequests = 0
    var destinationRequests: [String] = []
    let decision = folder.decision(
        for: photo,
        cardHash: {
            cardRequests += 1
            return "original"
        },
        destinationHash: { file in
            destinationRequests.append(file.name)
            return file.name == "renamed" ? "original" : "edited"
        })
    #expect(decision == .skip)
    #expect(cardRequests == 1)
    #expect(destinationRequests == ["A.DNG", "renamed"])
}

@Test(arguments: ["A.DNG", "other.jpg", "", "old:\0name", String(repeating: "a", count: 300)])
func matchingContentSkipsRegardlessOfName(name: String) {
    let folder = DestinationFolder(files: [FileDetails(name: name, size: 10)])
    let result = folder.decision(for: photo, cardHash: { "same" }, destinationHash: { _ in "same" })
    #expect(result == .skip)
}

@Test func differentContentWithSameSizeAndCaptureNeedsANameMatch() {
    let other = FileDetails(name: "A.JPG", size: 10, captureTime: capture, camera: "M")
    let folder = DestinationFolder(files: [other])
    let result = folder.decision(for: photo, cardHash: { "one" }, destinationHash: { _ in "two" })
    #expect(result == .import)
}

@Test func sameNameAndCaptureWithDifferentContentIsUnselected() {
    let file = FileDetails(
        name: "A.DNG", size: 10, captureTime: CaptureTime(seconds: 123), camera: "M")
    let folder = DestinationFolder(files: [file])
    let result = folder.decision(for: file, cardHash: { "one" }, destinationHash: { _ in "two" })
    #expect(result == .leaveUnselected)
}

@Test(arguments: [Int64.min, 0, Int64.max])
func anySizeCanMatchByContent(size: Int64) {
    let file = FileDetails(name: "A", size: size)
    let folder = DestinationFolder(files: [FileDetails(name: "", size: size)])
    let result = folder.decision(for: file, cardHash: { "same" }, destinationHash: { _ in "same" })
    #expect(result == .skip)
}

@Test func differingSizesNeverRequestHashes() {
    let folder = DestinationFolder(files: [
        FileDetails(name: "", size: .min),
        FileDetails(name: "notes:old", size: 0),
        FileDetails(name: "A.dng", size: .max),
        FileDetails(name: "A.JPG", size: 11, captureTime: capture, camera: "M"),
    ])
    #expect(folder.decisionWithoutHashing(for: photo) == .importWithNewName)
    let jpeg = FileDetails(name: "a.jpg", size: 10, captureTime: capture, camera: "M")
    #expect(folder.decisionWithoutHashing(for: jpeg) == .leaveUnselected)
    #expect(folder.decisionWithoutHashing(for: FileDetails(name: "B", size: 10)) == .import)
}

@Test func nameClashesUseTheSameUnicodeFoldingAsFileNames() {
    let longName = String(repeating: "e\u{301}", count: 100) + ".JPG"
    let folder = DestinationFolder(files: [
        FileDetails(name: "STRASSE.jpg", size: 1),
        FileDetails(name: longName, size: 1),
    ])
    for name in ["Straße.JPG", String(repeating: "é", count: 100) + ".jpg"] {
        let file = FileDetails(name: name, size: 2)
        #expect(folder.decisionWithoutHashing(for: file) == .importWithNewName)
    }
}

@Test func anyMatchingCaptureAmongNamesThatCompareEqualIsUnselected() {
    let first = FileDetails(name: "a.dng", size: 1)
    let second = FileDetails(name: "A.DNG", size: 2, captureTime: capture, camera: "M")
    for files in [[first, second], [second, first]] {
        let folder = DestinationFolder(files: files)
        #expect(folder.decisionWithoutHashing(for: photo) == .leaveUnselected)
    }
}

@Test(arguments: [
    (CaptureTime(seconds: 123), DuplicateDecision.leaveUnselected),
    (CaptureTime(seconds: 123, nanoseconds: 456), .leaveUnselected),
    (CaptureTime(seconds: 123, nanoseconds: 455), .importWithNewName),
    (CaptureTime(seconds: 123, nanoseconds: 0), .importWithNewName),
    (CaptureTime(seconds: 124), .importWithNewName),
    (CaptureTime(seconds: 124, nanoseconds: 456), .importWithNewName),
])
func captureTimesUseThePrecisionBothFilesHave(time: CaptureTime, expected: DuplicateDecision) {
    let other = FileDetails(name: "A.DNG", size: 9, captureTime: time, camera: "M")
    #expect(DestinationFolder(files: [other]).decisionWithoutHashing(for: photo) == expected)
    #expect(DestinationFolder(files: [photo]).decisionWithoutHashing(for: other) == expected)
}

@Test(arguments: [
    FileDetails(name: "A.DNG", size: 9, captureTime: capture, camera: "SL"),
    FileDetails(name: "A.DNG", size: 9, captureTime: capture),
    FileDetails(name: "A.DNG", size: 9, camera: "M"),
    FileDetails(name: "A.DNG", size: 9),
])
func differentCameraOrMissingDetailsOnEitherFileNeedsANewName(other: FileDetails) {
    for (card, existing) in [(photo, other), (other, photo)] {
        let folder = DestinationFolder(files: [existing])
        #expect(folder.decisionWithoutHashing(for: card) == .importWithNewName)
    }
}

@Test(arguments: [
    FileDetails(name: "A.DNG", size: 10, camera: "M"),
    FileDetails(name: "A.DNG", size: 10, captureTime: capture),
    FileDetails(name: "A.DNG", size: 10, captureTime: capture, camera: ""),
    FileDetails(name: "A.DNG", size: 10, captureTime: capture, camera: "  "),
    FileDetails(name: "A.DNG", size: 10),
])
func missingDetailsOnBothFilesDoNotMatch(file: FileDetails) {
    let folder = DestinationFolder(files: [file])
    let result = folder.decision(for: file, cardHash: { "one" }, destinationHash: { _ in "two" })
    #expect(result == .importWithNewName)
}

@Test func completedCopiesCountByContentAndFinalNameInTheirFolder() {
    var folder = DestinationFolder(files: [FileDetails(name: "A.DNG", size: 5)])
    let otherFolder = DestinationFolder()
    #expect(folder.decisionWithoutHashing(for: photo) == .importWithNewName)

    folder.add(FileDetails(name: "A-1.DNG", size: 10, captureTime: capture, camera: "M"))
    let result = folder.decision(
        for: photo, cardHash: { "same" },
        destinationHash: { file in
            #expect(file.name == "A-1.DNG")
            return "same"
        })
    #expect(result == .skip)
    let later = FileDetails(name: "a-1.dng", size: 11, captureTime: capture, camera: "M")
    #expect(folder.decisionWithoutHashing(for: later) == .leaveUnselected)
    #expect(otherFolder.decisionWithoutHashing(for: photo) == .import)
}

@Test(arguments: ["A.xmp", "A.DNG.XmP"])
func sidecarFollowsTheChosenPhotoWithoutHashing(name: String) {
    let xmp = FileDetails(name: name, size: 50)
    let folder = DestinationFolder(files: [xmp])
    for decision in [DuplicateDecision.skip, .leaveUnselected, .importWithNewName] {
        #expect(folder.decisionWithoutHashing(for: xmp, photoDecision: decision) == decision)
    }
}

@Test func renamedPhotoRequiresANewSidecarNameEvenInAnEmptyFolder() {
    let result = DestinationFolder().decisionWithoutHashing(
        for: xmp, photoDecision: .importWithNewName)
    #expect(result == .importWithNewName)
}

@Test func identicalSidecarUnderAnotherNameOnlyCountsWithoutAPhoto() {
    let existing = DestinationFolder(files: [FileDetails(name: "old.xmp", size: 50)])
    #expect(existing.decisionWithoutHashing(for: xmp, photoDecision: .import) == .import)
    let result = existing.decision(
        for: xmp, cardHash: { "same" }, destinationHash: { _ in "same" })
    #expect(result == .skip)
}

@Test func sidecarSizeMismatchRequiresANewNameWithoutHashing() {
    let folder = DestinationFolder(files: [
        FileDetails(name: "old.xmp", size: 50),
        FileDetails(name: "a.XMP", size: 30, captureTime: capture, camera: "M"),
    ])
    let result = folder.decisionWithoutHashing(for: xmp, photoDecision: .import)
    #expect(result == .importWithNewName)
}

@Test(arguments: [("same", DuplicateDecision.skip), ("edited", .importWithNewName)])
func importedPhotoChecksOnlySidecarsWithMatchingNameAndSize(
    existingHash: String, expected: DuplicateDecision
) {
    let folder = DestinationFolder(files: [
        FileDetails(name: "other.xmp", size: 50),
        FileDetails(name: "a.xmp", size: 40),
        FileDetails(name: "A.XMP", size: 50, captureTime: capture, camera: "M"),
    ])
    var requested: [String] = []
    let result = folder.decision(
        for: xmp, photoDecision: .import, cardHash: { "same" },
        destinationHash: { file in
            requested.append(file.name)
            return file.name == "A.XMP" ? existingHash : "same"
        })
    #expect(requested == ["A.XMP"])
    #expect(result == expected)
}

@Test func sidecarWithoutAPhotoUsesTheOrdinaryNameAndCaptureRules() {
    var folder = DestinationFolder()
    #expect(folder.decisionWithoutHashing(for: xmp) == .import)
    folder.add(FileDetails(name: "a.XMP", size: 30))
    #expect(folder.decisionWithoutHashing(for: xmp) == .importWithNewName)
    folder.add(FileDetails(name: "A.xmp", size: 35, captureTime: capture, camera: "M"))
    #expect(folder.decisionWithoutHashing(for: xmp) == .leaveUnselected)
}
