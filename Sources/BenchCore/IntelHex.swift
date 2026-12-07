import Foundation

/// A contiguous block of firmware bytes to be written at `address`.
public struct FirmwareSegment: Equatable {
    public var address: Int
    public var bytes: [UInt8]
    public init(address: Int, bytes: [UInt8]) {
        self.address = address
        self.bytes = bytes
    }
}

public enum IntelHexError: Error, CustomStringConvertible {
    case badLine(Int)
    case badChecksum(Int)

    public var description: String {
        switch self {
        case .badLine(let n): return "Malformed Intel HEX record on line \(n)"
        case .badChecksum(let n): return "Intel HEX checksum error on line \(n)"
        }
    }
}

public enum IntelHex {
    /// Parses Intel HEX text and merges adjacent data records into segments.
    public static func parse(_ text: String) throws -> [FirmwareSegment] {
        var segments: [FirmwareSegment] = []
        var upper = 0
        var lineNo = 0
        for rawLine in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            lineNo += 1
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            guard line.first == ":", line.count >= 11, (line.count - 1) % 2 == 0 else {
                throw IntelHexError.badLine(lineNo)
            }
            var bytes: [UInt8] = []
            bytes.reserveCapacity((line.count - 1) / 2)
            var idx = line.index(after: line.startIndex)
            while idx < line.endIndex {
                let next = line.index(idx, offsetBy: 2)
                guard let b = UInt8(line[idx..<next], radix: 16) else { throw IntelHexError.badLine(lineNo) }
                bytes.append(b)
                idx = next
            }
            let count = Int(bytes[0])
            guard bytes.count == count + 5 else { throw IntelHexError.badLine(lineNo) }
            let sum = bytes.reduce(0) { ($0 + Int($1)) & 0xFF }
            guard sum == 0 else { throw IntelHexError.badChecksum(lineNo) }
            let addr = (Int(bytes[1]) << 8) | Int(bytes[2])
            let type = bytes[3]
            let data = Array(bytes[4..<(4 + count)])
            switch type {
            case 0x00:
                let full = upper + addr
                if var last = segments.last, last.address + last.bytes.count == full {
                    last.bytes.append(contentsOf: data)
                    segments[segments.count - 1] = last
                } else {
                    segments.append(FirmwareSegment(address: full, bytes: data))
                }
            case 0x01:
                return segments
            case 0x02:
                upper = ((Int(data[0]) << 8) | Int(data[1])) << 4
            case 0x04:
                upper = ((Int(data[0]) << 8) | Int(data[1])) << 16
            default:
                continue
            }
        }
        return segments
    }
}
