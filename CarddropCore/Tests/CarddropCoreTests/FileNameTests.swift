import CarddropCore
import Testing

@Test func availableNamesStayUnchanged() throws {
    let names = ["L1000123.JpG", "L1000123.DNG", "L1000123.xmp", "L1000123.DNG.XMP"]
    let existing = ["L1000123-1.DNG", "L1000123.MOV", "L10001234.JPG"]
    #expect(try destinationFileNames(for: names, existingNames: existing) == names)
}

@Test(arguments: ["l1000123.dng", "L1000123.JPG", "l1000123.XMP", "L1000123.dng.xmp"])
func oneClashRenamesTheWholeSet(taken: String) throws {
    let names = ["L1000123.DNG", "l1000123.JpG", "L1000123.xmp", "L1000123.DnG.XmP"]
    let expected = ["L1000123-1.DNG", "l1000123-1.JpG", "L1000123-1.xmp", "L1000123-1.DnG.XmP"]
    #expect(try destinationFileNames(for: names, existingNames: [taken]) == expected)
}

@Test func lowestSuffixFreeForEveryFile() throws {
    let names = ["A.DNG", "A.JPG", "A.xmp", "A.DNG.xmp"]
    let existing = ["a.jpg", "A-1.dng", "a-2.JPG", "A-3.XMP", "a-4.dng.XMP", "A-6.JPG"]
    let expected = ["A-5.DNG", "A-5.JPG", "A-5.xmp", "A-5.DNG.xmp"]
    #expect(try destinationFileNames(for: names, existingNames: existing) == expected)
}

@Test func suffixContinuesPastNine() throws {
    let existing = ["clip.MOV"] + (1...9).map { "clip-\($0).mov" }
    #expect(try destinationFileNames(for: ["clip.MOV"], existingNames: existing) == ["clip-10.MOV"])
}

@Test func severalDotsAndBothSidecarStyles() throws {
    let names = ["trip.v2.xmp", "trip.v2.cr3.xmp", "trip.v2.CR3"]
    let expected = ["trip.v2-1.xmp", "trip.v2-1.cr3.xmp", "trip.v2-1.CR3"]
    #expect(try destinationFileNames(for: names, existingNames: ["trip.v2.cr3"]) == expected)
}

@Test func dngSidecarWithoutTheDNG() throws {
    let names = ["trip.02.DnG.XmP"]
    #expect(try destinationFileNames(for: names, existingNames: names) == ["trip.02-1.DnG.XmP"])
}

@Test(arguments: [
    ("IMG42.JPG", "IMG42-1.JPG"),
    ("IMG-7.DNG", "IMG-7-1.DNG"),
    ("clip.03.final.MOV", "clip.03.final-1.MOV"),
    ("IMG42", "IMG42-1"),
    (".hidden", ".hidden-1"),
])
func suffixPreservesTheOriginalStem(name: String, expected: String) throws {
    #expect(try destinationFileNames(for: [name], existingNames: [name]) == [expected])
}

@Test func unicodeCaseComparisonPreservesSpelling() throws {
    let result = try destinationFileNames(for: ["Straße.JPG"], existingNames: ["STRASSE.jpg"])
    #expect(result == ["Straße-1.JPG"])
}

@Test(arguments: [["A.JPG", "A.JPG"], ["A.JPG", "a.jpg"]])
func duplicateNamesInOneSet(names: [String]) {
    #expect(throws: FileNameError.duplicateName) {
        try destinationFileNames(for: names, existingNames: [])
    }
}

@Test func unsafeImportNames() {
    let unsafe = [
        "", " ", ".", "..", "/tmp/file", "../file", "dir/file", "dir\\file", "dir:file",
        "a\0b", "a\nb", "a\r\nb", "a\tb", "a\u{7f}b", "a\u{2028}b", "a/\u{301}b",
    ]
    for name in unsafe {
        #expect(throws: FileNameError.invalidName) {
            try destinationFileNames(for: ["safe.JPG", name], existingNames: [])
        }
    }
}

@Test func existingNamesDoNotBlockImports() throws {
    let names = ["A.DNG", "A.JPG"]
    let existing = ["Icon\r", "notes:old", String(repeating: "é", count: 128)]
    #expect(try destinationFileNames(for: names, existingNames: existing) == names)

    let taken = existing + ["a.dng", "a-1.jpg"]
    let expected = ["A-2.DNG", "A-2.JPG"]
    #expect(try destinationFileNames(for: names, existingNames: taken) == expected)
}

@Test func longExistingNamesStillCountAsClashes() throws {
    let stem = String(repeating: "é", count: 100)
    let existing = String(repeating: "e\u{301}", count: 100) + ".jpg"
    #expect(existing.utf8.count > 255)
    let result = try destinationFileNames(for: [stem + ".JPG"], existingNames: [existing])
    #expect(result == [stem + "-1.JPG"])
}

@Test func fileNameByteLimit() throws {
    let photo = String(repeating: "é", count: 123) + "1.DNG"
    let sidecar = photo + ".xmp"
    let names = [photo, sidecar]
    #expect(sidecar.utf8.count == 255)
    #expect(try destinationFileNames(for: names, existingNames: []) == names)
    #expect(throws: FileNameError.nameTooLong) {
        try destinationFileNames(for: ["a" + sidecar], existingNames: [])
    }
    #expect(throws: FileNameError.nameTooLong) {
        try destinationFileNames(for: names, existingNames: [photo])
    }
}

@Test func suffixLengthCountsTowardsTheLimit() throws {
    let stem = String(repeating: "A", count: 249)
    let name = stem + ".DNG"
    #expect(try destinationFileNames(for: [name], existingNames: [name]) == [stem + "-1.DNG"])
    let existing = [name] + (1...9).map { "\(stem)-\($0).DNG" }
    #expect(throws: FileNameError.nameTooLong) {
        try destinationFileNames(for: [name], existingNames: existing)
    }
}
