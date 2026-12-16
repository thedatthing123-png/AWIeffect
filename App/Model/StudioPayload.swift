/// Large optional text records used to take their full inline size in every
/// Layer, even on an empty image. SwiftUI can hold many copies simultaneously
/// while building the inspector. Share immutable snapshots until the next edit.
@propertyWrapper
struct StudioPayload<Value: Codable & Equatable>: Codable, Equatable {
    private final class Snapshot {
        let value: Value
        init(_ value: Value) { self.value = value }
    }
    private var snapshot: Snapshot?

    init(wrappedValue: Value?) { snapshot = wrappedValue.map(Snapshot.init) }

    var wrappedValue: Value? {
        get { snapshot?.value }
        set { snapshot = newValue.map(Snapshot.init) }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.snapshot === rhs.snapshot || lhs.wrappedValue == rhs.wrappedValue
    }

    init(from decoder: Decoder) throws {
        self.init(wrappedValue: try decoder.singleValueContainer().decode(Value?.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue)
    }
}

// Preserve the existing wire format, including omitted nil fields.
extension KeyedEncodingContainer {
    mutating func encode<T>(_ payload: StudioPayload<T>, forKey key: Key) throws {
        try encodeIfPresent(payload.wrappedValue, forKey: key)
    }
}

extension KeyedDecodingContainer {
    func decode<T>(_ type: StudioPayload<T>.Type, forKey key: Key) throws -> StudioPayload<T> {
        StudioPayload(wrappedValue: try decodeIfPresent(T.self, forKey: key))
    }
}
