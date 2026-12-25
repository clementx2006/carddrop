public enum FolderPathError: Error {
    case invalidDate
    case invalidLayout
}

public enum FolderPathPart: String, Sendable {
    case year = "YYYY"
    case shortYear = "YY"
    case month = "M"
    case paddedMonth = "MM"
    case abbreviatedMonth = "MMM"
    case monthName = "MMMM"
    case day = "D"
    case paddedDay = "DD"
    case hyphen = "-"
    case underscore = "_"
    case space = " "
    case subfolder = "/"

    fileprivate var isSeparator: Bool {
        switch self {
        case .hyphen, .underscore, .space, .subfolder: true
        default: false
        }
    }
}

public struct CaptureDate: Sendable {
    public let year: Int
    public let month: Int
    public let day: Int

    private static let monthNames = [
        "January", "February", "March", "April", "May", "June",
        "July", "August", "September", "October", "November", "December",
    ]

    public init(year: Int, month: Int, day: Int) throws(FolderPathError) {
        guard (1...9999).contains(year), (1...12).contains(month) else {
            throw .invalidDate
        }
        let leapYear = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let daysInMonth = [31, leapYear ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard (1...daysInMonth[month - 1]).contains(day) else {
            throw .invalidDate
        }
        self.year = year
        self.month = month
        self.day = day
    }

    public func folderPath(
        layout: [FolderPathPart] = [.year, .subfolder, .monthName, .subfolder, .day]
    ) throws(FolderPathError) -> String {
        let maxNameBytes = 255
        let maxPathBytes = 1023

        // Each part contributes at least one byte to the relative path.
        guard !layout.isEmpty, layout.count <= maxPathBytes else { throw .invalidLayout }

        var names: [String] = []
        for folder in layout.split(separator: .subfolder, omittingEmptySubsequences: false) {
            guard let first = folder.first, let last = folder.last,
                !first.isSeparator, !last.isSeparator
            else { throw .invalidLayout }

            let name = folder.map(render).joined()
            guard name.utf8.count <= maxNameBytes else { throw .invalidLayout }
            names.append(name)
        }

        let path = names.joined(separator: "/")
        guard path.utf8.count <= maxPathBytes else { throw .invalidLayout }
        return path
    }

    private func render(_ part: FolderPathPart) -> String {
        switch part {
        case .year: padded(year, to: 4)
        case .shortYear: padded(year % 100, to: 2)
        case .month: String(month)
        case .paddedMonth: padded(month, to: 2)
        case .abbreviatedMonth: String(Self.monthNames[month - 1].prefix(3))
        case .monthName: Self.monthNames[month - 1]
        case .day: String(day)
        case .paddedDay: padded(day, to: 2)
        case .hyphen, .underscore, .space, .subfolder: part.rawValue
        }
    }

    private func padded(_ number: Int, to width: Int) -> String {
        let digits = String(number)
        return String(repeating: "0", count: width - digits.count) + digits
    }
}
