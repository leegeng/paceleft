import Foundation

/// Lenient, Sendable JSON tree for defensive decoding of undocumented provider responses.
/// Unknown keys are simply never read; type mismatches yield nil instead of throwing.
public enum JSONValue: Sendable, Hashable, Decodable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else if let o = try? c.decode([String: JSONValue].self) { self = .object(o) }
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "unsupported JSON value") }
    }

    public static func parse(_ data: Data) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: data)
    }

    public subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] } else { return nil }
    }

    public var object: [String: JSONValue]? { if case .object(let o) = self { o } else { nil } }
    public var array: [JSONValue]? { if case .array(let a) = self { a } else { nil } }
    public var isNull: Bool { if case .null = self { true } else { false } }

    public var bool: Bool? { if case .bool(let b) = self { b } else { nil } }

    /// Number, or a string that holds a finite number (providers send "92").
    public var double: Double? {
        switch self {
        case .number(let n): return n.isFinite ? n : nil
        case .string(let s):
            guard let n = Double(s.trimmingCharacters(in: .whitespaces)), n.isFinite else { return nil }
            return n
        default: return nil
        }
    }

    public var int: Int? {
        guard let d = double, d.rounded() == d, abs(d) < 9.0e15 else { return nil }
        return Int(d)
    }

    public var string: String? { if case .string(let s) = self { s } else { nil } }
}

/// Parses provider timestamps: ISO-8601 with any fractional precision and Z or ±hh:mm offsets.
public enum TimestampParser {
    public static func iso8601(_ raw: String?) -> Date? {
        guard var s = raw?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        // Normalize fractional seconds to milliseconds; Foundation's parser is picky about >3 digits.
        var fraction: Double = 0
        if let dot = s.firstIndex(of: "."), let tIndex = s.firstIndex(of: "T"), dot > tIndex {
            let afterDot = s.index(after: dot)
            let end = s[afterDot...].firstIndex { !$0.isNumber } ?? s.endIndex
            let digits = String(s[afterDot..<end])
            guard !digits.isEmpty else { return nil }
            fraction = Double("0." + digits) ?? 0
            s.removeSubrange(dot..<end)
        }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        guard let base = f.date(from: s) else { return nil }
        return base.addingTimeInterval(fraction)
    }

    /// Unix epoch seconds; rejects values that look like milliseconds or are non-positive.
    public static func epochSeconds(_ value: Double?) -> Date? {
        guard let v = value, v.isFinite, v > 0, v < 1.0e11 else { return nil }
        return Date(timeIntervalSince1970: v)
    }
}
