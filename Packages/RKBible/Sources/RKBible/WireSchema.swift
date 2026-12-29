import RKTypeset
import enum RSFormat.JSONValue
import struct RSFormat.JSONObject

/// 構造化出力のスキーマの部品（§6.7）。数や長さの制約は書けないので、アプリの側で確かめる。
public enum WireSchema {
    public static func object(_ fields: KeyValuePairs<String, JSONValue>) -> JSONValue {
        [
            "type": "object", "additionalProperties": false, "required": JSONValue(strings: fields.map(\.key)),
            "properties": .object(JSONObject(fields.map { ($0.key, $0.value) })),
        ]
    }
    public static func array(_ item: JSONValue) -> JSONValue { ["type": "array", "items": item] }
    public static func choice(_ values: [String]) -> JSONValue { ["type": "string", "enum": JSONValue(strings: values)] }
    public static let string: JSONValue = ["type": "string"]
    public static let number: JSONValue = ["type": "number"]
    public static let nullableString: JSONValue = ["type": ["string", "null"]]

    /// `rs-print-wire/1` のブロック 1 つ。どの `k` にどのキーを書けるかは、`unflatten` が確かめる。
    public static let block: JSONValue = object([
        "bid": string, "sid": string, "parent": nullableString, "slot": nullableString, "k": choice(Content.kinds + ["part"]), "smd": string,
        "attrs": array(object(["key": choice(attributeKeys), "value": string])), "src": array(string), "lineage": array(string),
    ])

    static let attributeKeys: [String] = (Set(WireSpec.table.values.flatMap { $0.attrs.map(\.key) }).union(["quote"])).sorted()
}
