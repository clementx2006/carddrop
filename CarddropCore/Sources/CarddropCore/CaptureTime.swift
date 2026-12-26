import Foundation

extension CaptureTime {
    public func folderDate() throws(FolderPathError) -> CaptureDate {
        var date = tm()
        guard var timestamp = time_t(exactly: seconds), gmtime_r(&timestamp, &date) != nil else {
            throw .invalidDate
        }
        return try CaptureDate(
            year: Int(date.tm_year) + 1900, month: Int(date.tm_mon) + 1, day: Int(date.tm_mday))
    }
}

public func photoCaptureTime(
    recorded: CaptureTime?, modified: CaptureTime
) -> (time: CaptureTime, flagged: Bool) {
    (recorded ?? modified, recorded == nil)
}

private let offsetsInMinutes: [Int64] =
    (-12...14).map { $0 * 60 } + [
        -570, -210, -150, 210, 270, 330, 345, 390, 525, 570, 630, 765, 825,
    ]

public func videoCaptureTime(
    embedded: CaptureTime?, duration: TimeInterval? = nil, modified: CaptureTime
) -> (time: CaptureTime, flagged: Bool) {
    let startOf1971: Int64 = 365 * 86_400
    guard let embedded, embedded.seconds >= startOf1971, (try? embedded.folderDate()) != nil
    else { return (modified, true) }

    let (seconds, overflow) = modified.seconds.subtractingReportingOverflow(embedded.seconds)
    guard !overflow else { return (embedded, true) }

    // Compare at the camera's nanosecond precision, including the one-minute boundaries.
    let minute = 60e9
    let fraction = Double(modified.nanoseconds ?? 0) - Double(embedded.nanoseconds ?? 0)
    let endDifference = Double(seconds) * 1e9 + fraction
    let startDifference = endDifference - (max(0, duration ?? 0) * 1e9).rounded()
    func matches(_ minutes: Int64) -> Bool {
        let offset = Double(minutes) * minute
        return abs(endDifference - offset) <= minute || abs(startDifference - offset) <= minute
    }

    if matches(0) { return (embedded, false) }
    let offsets = offsetsInMinutes.filter(matches)
    guard offsets.count == 1, let minutes = offsets.first else { return (embedded, true) }

    let (adjusted, outOfRange) = embedded.seconds.addingReportingOverflow(minutes * 60)
    guard !outOfRange else { return (embedded, true) }
    return (CaptureTime(seconds: adjusted, nanoseconds: embedded.nanoseconds), false)
}
