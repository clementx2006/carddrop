import CarddropCore
import Testing

private let june30: Int64 = 1_782_777_600
private let july1: Int64 = 1_782_864_000

private func time(
    _ hour: Int64, _ minute: Int64 = 0, _ second: Int64 = 0, on day: Int64 = june30
) -> CaptureTime {
    CaptureTime(seconds: day + hour * 3600 + minute * 60 + second)
}

@Test(arguments: [
    (-62_135_596_800, "0001/January/1"),
    (-2_203_891_200, "1900/March/1"),
    (-1, "1969/December/31"),
    (0, "1970/January/1"),
    (951_782_400, "2000/February/29"),
    (1_709_251_199, "2024/February/29"),
    (1_709_251_200, "2024/March/1"),
    (1_798_761_599, "2026/December/31"),
    (1_798_761_600, "2027/January/1"),
    (253_402_300_799, "9999/December/31"),
])
func folderDateUsesTheCameraClock(seconds: Int64, path: String) throws {
    let date = try CaptureTime(seconds: seconds, nanoseconds: 999_999_999).folderDate()
    #expect(try date.folderPath() == path)
}

@Test(arguments: [Int64.min, -62_135_596_801, 253_402_300_800, Int64.max])
func folderDateOutsideSupportedYears(seconds: Int64) {
    #expect(throws: FolderPathError.invalidDate) {
        try CaptureTime(seconds: seconds).folderDate()
    }
}

@Test func photoKeepsRecordedTimeEvenBefore1970() {
    let recorded = CaptureTime(seconds: -1, nanoseconds: 123)
    let result = photoCaptureTime(recorded: recorded, modified: time(14))
    #expect(result.time.seconds == -1)
    #expect(result.time.nanoseconds == 123)
    #expect(!result.flagged)
}

@Test func missingOrUnusableCaptureTimesUseModificationTime() {
    let modified = CaptureTime(seconds: july1, nanoseconds: 456)
    for result in [
        photoCaptureTime(recorded: nil, modified: modified),
        videoCaptureTime(embedded: nil, modified: modified),
        videoCaptureTime(embedded: CaptureTime(seconds: .min), modified: modified),
        videoCaptureTime(embedded: CaptureTime(seconds: 31_535_999), modified: modified),
    ] {
        #expect(result.time.seconds == modified.seconds)
        #expect(result.time.nanoseconds == modified.nanoseconds)
        #expect(result.flagged)
    }
}

@Test(arguments: [
    (time(14), time(14, 1, 30), 90.0, time(14), false),
    (time(13), time(14, 1, 30), 90, time(14), false),
    (time(22, 10), time(7, 11, 30, on: july1), 90, time(7, 10, on: july1), false),
    (time(10), time(12), 3600, time(10), true),
    (time(10), time(11), 3600, time(10), false),
    (time(11), time(11), 3600, time(11), false),
    (time(13), time(14), 90, time(14), false),
    (time(13), time(14, 0, 45), 90, time(14), false),
    (time(14), time(14), 90, time(14), false),
    (time(14), time(14, 20), 90, time(14), true),
])
func videoChecksBothClipEndpoints(
    embedded: CaptureTime, modified: CaptureTime, duration: Double, expected: CaptureTime,
    flagged: Bool
) {
    let result = videoCaptureTime(embedded: embedded, duration: duration, modified: modified)
    #expect(result.time.seconds == expected.seconds)
    #expect(result.flagged == flagged)
}

@Test(arguments: [
    (-12, 0), (-9, -30), (-3, -30), (-2, -30), (3, 30), (4, 30), (5, 30), (5, 45),
    (6, 30), (8, 45), (9, 30), (10, 30), (12, 45), (13, 45), (14, 0),
])
func videoAppliesRealOffsetsAndKeepsFractions(hours: Int64, minutes: Int64) {
    let embedded = CaptureTime(seconds: july1, nanoseconds: 123)
    let expected = july1 + hours * 3600 + minutes * 60
    let modified = CaptureTime(seconds: expected + 90)
    let result = videoCaptureTime(embedded: embedded, duration: 90, modified: modified)
    #expect(result.time.seconds == expected)
    #expect(result.time.nanoseconds == 123)
    #expect(!result.flagged)
}

@Test(arguments: [-780, -330, -45, 30, 75, 750, 900])
func videoRejectsOtherOffsets(minutes: Int64) {
    let modified = CaptureTime(seconds: july1 + minutes * 60)
    let result = videoCaptureTime(embedded: time(0, on: july1), duration: 90, modified: modified)
    #expect(result.time.seconds == july1)
    #expect(result.flagged)
}

@Test(arguments: [(-61, true), (-60, false), (150, false), (151, true)])
func oneMinuteAllowanceIncludesBothEdges(delta: Int64, flagged: Bool) {
    for offset: Int64 in [0, 3600] {
        let modified = CaptureTime(seconds: june30 + offset + delta)
        let result = videoCaptureTime(embedded: time(0), duration: 90, modified: modified)
        #expect(result.time.seconds == june30 + (flagged ? 0 : offset))
        #expect(result.flagged == flagged)
    }
}

@Test(arguments: [(300_000_000, false), (300_000_001, true)])
func fractionalDurationAtTheOneMinuteLimit(nanoseconds: Int, flagged: Bool) {
    let modified = CaptureTime(seconds: june30 + 150, nanoseconds: nanoseconds)
    let result = videoCaptureTime(embedded: time(0), duration: 90.3, modified: modified)
    #expect(result.flagged == flagged)
}

@Test(arguments: [(60, false), (61, true)])
func missingDurationCountsAsZero(delta: Int64, flagged: Bool) {
    let embedded = CaptureTime(seconds: 31_536_000)
    let modified = CaptureTime(seconds: embedded.seconds + delta)
    let result = videoCaptureTime(embedded: embedded, modified: modified)
    #expect(result.time.seconds == embedded.seconds)
    #expect(result.flagged == flagged)
}

@Test(arguments: [253_402_300_800, Int64.max - 3540, Int64.max])
func videoAfterYear9999UsesTheModificationTime(seconds: Int64) {
    let modified = time(12)
    let result = videoCaptureTime(embedded: CaptureTime(seconds: seconds), modified: modified)
    #expect(result.time.seconds == modified.seconds)
    #expect(result.flagged)
}

@Test func lastSecondOfYear9999IsValidAndExtremeDifferencesCannotOverflow() {
    let latest = CaptureTime(seconds: 253_402_300_799)
    let valid = videoCaptureTime(embedded: latest, modified: latest)
    #expect(valid.time.seconds == latest.seconds)
    #expect(!valid.flagged)

    let earliest = CaptureTime(seconds: .min, nanoseconds: .min)
    let difference = videoCaptureTime(embedded: latest, duration: 90, modified: earliest)
    #expect(difference.time.seconds == latest.seconds)
    #expect(difference.flagged)
}

@Test(arguments: [Double.nan, .infinity, -.infinity, .greatestFiniteMagnitude, -3600])
func damagedDurationsDoNotPreventAnEndTimeMatch(duration: Double) {
    let result = videoCaptureTime(embedded: time(10), duration: duration, modified: time(11))
    #expect(result.time.seconds == time(11).seconds)
    #expect(!result.flagged)
}
