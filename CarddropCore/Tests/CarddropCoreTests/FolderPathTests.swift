import CarddropCore
import Testing

@Test func defaultFolderPath() throws {
    let date = try CaptureDate(year: 2026, month: 12, day: 9)
    #expect(try date.folderPath() == "2026/December/9")
}

@Test func numericFieldsAndPadding() throws {
    let date = try CaptureDate(year: 2005, month: 3, day: 7)
    #expect(try date.folderPath(layout: [.shortYear, .hyphen, .month, .hyphen, .day]) == "05-3-7")
    #expect(try date.folderPath(layout: [.year, .paddedMonth, .paddedDay]) == "20050307")

    let lastDay = try CaptureDate(year: 9999, month: 12, day: 31)
    #expect(try lastDay.folderPath(layout: [.shortYear, .paddedMonth, .paddedDay]) == "991231")
    #expect(try lastDay.folderPath() == "9999/December/31")

    let firstDay = try CaptureDate(year: 1, month: 1, day: 1)
    #expect(try firstDay.folderPath() == "0001/January/1")
}

@Test func nestedAndRepeatedFields() throws {
    let date = try CaptureDate(year: 2026, month: 4, day: 15)
    let layout: [FolderPathPart] = [
        .year, .subfolder, .paddedMonth, .space, .monthName, .subfolder,
        .day, .underscore, .abbreviatedMonth, .hyphen, .year,
    ]
    #expect(try date.folderPath(layout: layout) == "2026/04 April/15_Apr-2026")
    #expect(try date.folderPath(layout: [.day]) == "15")
    #expect(try date.folderPath(layout: [.month, .month]) == "44")
    #expect(try date.folderPath(layout: [.day, .space, .hyphen, .space, .month]) == "15 - 4")
}

@Test(arguments: [
    (1, "Jan January"), (2, "Feb February"), (3, "Mar March"),
    (4, "Apr April"), (5, "May May"), (6, "Jun June"),
    (7, "Jul July"), (8, "Aug August"), (9, "Sep September"),
    (10, "Oct October"), (11, "Nov November"), (12, "Dec December"),
])
func englishMonthNames(month: Int, expected: String) throws {
    let date = try CaptureDate(year: 2026, month: month, day: 1)
    #expect(try date.folderPath(layout: [.abbreviatedMonth, .space, .monthName]) == expected)
}

@Test(arguments: [2000, 2024])
func leapDays(year: Int) throws {
    let date = try CaptureDate(year: year, month: 2, day: 29)
    #expect(try date.folderPath() == "\(year)/February/29")
}

@Test(arguments: [
    (0, 1, 1), (-1, 1, 1), (10000, 1, 1),
    (2026, 0, 1), (2026, 13, 1), (2026, 1, 0), (2026, 1, 32),
    (2026, 2, 31), (2026, 4, 31), (2026, 6, 31), (2026, 9, 31), (2026, 11, 31),
    (1900, 2, 29), (2026, 2, 29), (2024, 2, 30),
])
func invalidDates(year: Int, month: Int, day: Int) {
    #expect(throws: FolderPathError.invalidDate) {
        try CaptureDate(year: year, month: month, day: day)
    }
}

@Test(
    arguments: [
        [], [.space], [.subfolder], [.subfolder, .year], [.year, .subfolder],
        [.year, .subfolder, .subfolder, .day], [.year, .subfolder, .space, .subfolder, .day],
        [.hyphen, .day], [.month, .underscore], [.year, .space, .subfolder, .day],
    ] as [[FolderPathPart]])
func invalidLayouts(layout: [FolderPathPart]) throws {
    let date = try CaptureDate(year: 2026, month: 12, day: 9)
    #expect(throws: FolderPathError.invalidLayout) {
        try date.folderPath(layout: layout)
    }
}

@Test func invalidParts() {
    for rawValue in ["", ".", "..", "../", "/tmp", "a/b", "\\", ":", "\0", "\n", "text"] {
        #expect(FolderPathPart(rawValue: rawValue) == nil)
    }
}

@Test func folderAndPathLengthLimits() throws {
    let date = try CaptureDate(year: 2026, month: 1, day: 1)
    let name = Array(repeating: FolderPathPart.abbreviatedMonth, count: 85)
    #expect(try date.folderPath(layout: name).utf8.count == 255)
    #expect(throws: FolderPathError.invalidLayout) {
        try date.folderPath(layout: name + [.day])
    }

    let path = name + [.subfolder] + name + [.subfolder] + name + [.subfolder] + name
    #expect(try date.folderPath(layout: path).utf8.count == 1023)
    #expect(throws: FolderPathError.invalidLayout) {
        try date.folderPath(layout: path + [.subfolder, .day])
    }
}
