import Foundation

public enum FileNameError: Error {
    case invalidName
    case duplicateName
    case nameTooLong
}

/// Returns one set's destination names in the same order as the input.
public func destinationFileNames(
    for names: [String], existingNames: some Sequence<String>
) throws(FileNameError) -> [String] {
    var taken = Set<String>()
    for name in existingNames {
        taken.insert(fileNameComparisonKey(name))
    }
    return try destinationFileNames(for: names, taken: taken)
}

func destinationFileNames(
    for names: [String], taken: Set<String>
) throws(FileNameError) -> [String] {
    let originals = try Set(names.map(validatedKey))
    guard originals.count == names.count else { throw .duplicateName }
    guard !taken.isDisjoint(with: originals) else { return names }

    let parts = names.map { splitName($0, in: originals) }
    var number = 1
    while true {
        let candidates = parts.map { "\($0.stem)-\(number)\($0.ending)" }
        let keys = try Set(candidates.map(validatedKey))
        if keys.count == names.count, taken.isDisjoint(with: keys) {
            return candidates
        }
        number += 1
    }
}

func fileNameComparisonKey(_ name: some StringProtocol) -> String {
    name.folding(options: .caseInsensitive, locale: nil)
}

private let forbiddenCharacters = CharacterSet(charactersIn: "/\\:").union(.newlines)

private func validatedKey(_ name: String) throws(FileNameError) -> String {
    try validateFileName(name)
    return fileNameComparisonKey(name)
}

func validateFileName(_ name: String) throws(FileNameError) {
    let maxNameBytes = 255
    guard !name.allSatisfy(\.isWhitespace), name != ".", name != "..",
        !name.unicodeScalars.contains(where: {
            forbiddenCharacters.contains($0) || $0.properties.generalCategory == .control
        })
    else { throw .invalidName }
    guard name.utf8.count <= maxNameBytes else { throw .nameTooLong }
}

func splitName(
    _ name: String, in originals: Set<String>
) -> (stem: Substring, ending: Substring) {
    guard var dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name[...], "") }

    // Keep a media extension with .xmp, including .DNG.xmp without its DNG.
    let stem = name[..<dot]
    if name[dot...].lowercased() == ".xmp",
        let previousDot = stem.lastIndex(of: "."), previousDot != stem.startIndex,
        originals.contains(fileNameComparisonKey(stem)) || stem[previousDot...].lowercased() == ".dng"
    {
        dot = previousDot
    }
    return (name[..<dot], name[dot...])
}
