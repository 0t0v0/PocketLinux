import Foundation

enum TarExtractorError: LocalizedError {
    case unreadableArchive
    case invalidHeader
    case cannotWriteEntry(String)

    var errorDescription: String? {
        switch self {
        case .unreadableArchive: return "تعذّر قراءة أرشيف tar."
        case .invalidHeader: return "ترويسة أرشيف tar غير صالحة."
        case .cannotWriteEntry(let path): return "تعذّر استخراج الملف: \(path)"
        }
    }
}

/// Minimal POSIX ustar TAR extractor with zero external dependencies.
enum TarExtractor {
    private static let blockSize = 512

    static func extract(tarURL: URL, to destinationURL: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        guard let handle = try? FileHandle(forReadingFrom: tarURL) else {
            throw TarExtractorError.unreadableArchive
        }
        defer { try? handle.close() }

        let basePath = destinationURL.standardizedFileURL.path

        while true {
            guard let header = try handle.read(upToCount: blockSize), header.count == blockSize else {
                break
            }
            if header.allSatisfy({ $0 == 0 }) {
                break
            }

            let name = parseString(header, offset: 0, length: 100)
            let prefix = parseString(header, offset: 345, length: 155)
            let size = parseOctal(header, offset: 124, length: 12)
            let typeFlag = header[156]

            let fullRelative = prefix.isEmpty ? name : "\(prefix)/\(name)"
            let normalizedRelative = fullRelative
                .split(separator: "/")
                .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
                .joined(separator: "/")

            let entryURL = destinationURL.appendingPathComponent(normalizedRelative).standardizedFileURL
            let safeEntry = entryURL.path.hasPrefix(basePath) && !normalizedRelative.isEmpty

            switch typeFlag {
            case UInt8(ascii: "5"): // Directory
                if safeEntry {
                    try fm.createDirectory(at: entryURL, withIntermediateDirectories: true)
                }
            case 0, UInt8(ascii: "0"): // Regular file
                if safeEntry {
                    try fm.createDirectory(at: entryURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    guard fm.createFile(atPath: entryURL.path, contents: nil) else {
                        throw TarExtractorError.cannotWriteEntry(normalizedRelative)
                    }
                    let out = try FileHandle(forWritingTo: entryURL)
                    defer { try? out.close() }
                    var remaining = size
                    while remaining > 0 {
                        let chunkSize = Int(min(Int64(65536), remaining))
                        guard let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty else {
                            throw TarExtractorError.invalidHeader
                        }
                        try out.write(contentsOf: chunk)
                        remaining -= Int64(chunk.count)
                    }
                } else {
                    try skipBytes(handle: handle, count: size)
                }
            default:
                // Skip symlinks, pax headers, longname extensions, etc.
                try skipBytes(handle: handle, count: size)
            }

            let remainder = size % Int64(blockSize)
            if remainder != 0 {
                try skipBytes(handle: handle, count: Int64(blockSize) - remainder)
            }
        }
    }

    private static func skipBytes(handle: FileHandle, count: Int64) throws {
        guard count > 0 else { return }
        let current = try handle.offset()
        try handle.seek(toOffset: current + UInt64(count))
    }

    private static func parseString(_ data: Data, offset: Int, length: Int) -> String {
        let slice = data[offset..<(offset + length)]
        let trimmed = slice.prefix { $0 != 0 }
        return String(decoding: trimmed, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }

    private static func parseOctal(_ data: Data, offset: Int, length: Int) -> Int64 {
        let raw = parseString(data, offset: offset, length: length)
        return Int64(raw, radix: 8) ?? 0
    }
}
