public enum DuplicateDecision: Sendable {
    case skip
    case `import`
    case leaveUnselected
    case importWithNewName
}

public struct CaptureTime: Sendable {
    /// Whole seconds since 1970-01-01 on the camera's clock.
    public let seconds: Int64
    /// Nil when the camera only recorded whole seconds.
    public let nanoseconds: Int?

    public init(seconds: Int64, nanoseconds: Int? = nil) {
        self.seconds = seconds
        self.nanoseconds = nanoseconds
    }

    fileprivate func matches(_ other: CaptureTime) -> Bool {
        guard seconds == other.seconds else { return false }
        guard let nanoseconds, let fraction = other.nanoseconds else { return true }
        return nanoseconds == fraction
    }
}

public struct FileDetails: Sendable {
    public let name: String
    public let size: Int64
    public let captureTime: CaptureTime?
    public let camera: String?

    public init(
        name: String, size: Int64, captureTime: CaptureTime? = nil, camera: String? = nil
    ) {
        self.name = name
        self.size = size
        self.captureTime = captureTime
        self.camera = camera
    }

    func mayMatchContent(of other: FileDetails) -> Bool {
        size == other.size && matchesCapture(of: other) != false
    }

    // Missing details allow a content comparison but cannot establish a capture match.
    fileprivate func matchesCapture(of other: FileDetails) -> Bool? {
        guard let captureTime, let otherTime = other.captureTime,
            let camera, !camera.allSatisfy(\.isWhitespace),
            let otherCamera = other.camera, !otherCamera.allSatisfy(\.isWhitespace)
        else { return nil }
        return camera == otherCamera && captureTime.matches(otherTime)
    }
}

public struct DestinationFolder: Sendable {
    private var filesBySize: [Int64: [FileDetails]] = [:]
    private var filesByName: [String: [FileDetails]] = [:]

    public init(files: [FileDetails] = []) {
        for file in files { add(file) }
    }

    /// Add each completed copy under its final destination name.
    public mutating func add(_ file: FileDetails) {
        filesBySize[file.size, default: []].append(file)
        filesByName[fileNameComparisonKey(file.name), default: []].append(file)
    }

    /// For an XMP, pass the decision for the photo it accompanies, if any.
    public func decision<Digest: Equatable>(
        for file: FileDetails,
        photoDecision: DuplicateDecision? = nil,
        cardHash: () throws -> Digest,
        destinationHash: (FileDetails) throws -> Digest
    ) rethrows -> DuplicateDecision {
        try decision(
            for: file, photoDecision: photoDecision, captureDetails: { $0 },
            cardHash: cardHash, destinationHash: destinationHash)
    }

    func decision<Digest: Equatable>(
        for file: FileDetails, photoDecision: DuplicateDecision?,
        captureDetails: (FileDetails) throws -> FileDetails,
        cardHash: () throws -> Digest,
        destinationHash: (FileDetails) throws -> Digest
    ) rethrows -> DuplicateDecision {
        func matchesContent(in candidates: [FileDetails]) throws -> Bool {
            var cached: Digest?
            for candidate in candidates {
                guard try file.mayMatchContent(of: captureDetails(candidate)) else { continue }
                let hash = try cached ?? cardHash()
                cached = hash
                if try destinationHash(candidate) == hash { return true }
            }
            return false
        }

        let name = fileNameComparisonKey(file.name)
        if let photoDecision, name.hasSuffix(".xmp") {
            guard photoDecision == .import else { return photoDecision }
            guard let clashes = filesByName[name] else { return .import }
            let candidates = clashes.filter { $0.size == file.size }
            return try matchesContent(in: candidates) ? .skip : .importWithNewName
        }

        if try matchesContent(in: filesBySize[file.size] ?? []) { return .skip }
        guard let clashes = filesByName[name] else { return .import }
        if try clashes.contains(where: { try file.matchesCapture(of: captureDetails($0)) == true })
        {
            return .leaveUnselected
        }
        return .importWithNewName
    }
}
