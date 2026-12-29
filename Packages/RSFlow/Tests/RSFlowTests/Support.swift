import Foundation
import RSFlow
import RSFormat

/// 1 ステップだけのパターンを作る。
func makePattern(slot: FlowSlot = .extra, id: String = "wf-20270101-0001", params: JSONObject = [:], _ steps: [JSONValue]) throws -> FlowPattern {
    try FlowPattern(json: patternJSON(slot: slot, id: id, params: params, steps))
}
func patternJSON(slot: FlowSlot = .extra, id: String = "wf-20270101-0001", params: JSONObject = [:], _ steps: [JSONValue]) -> JSONValue {
    [
        "format": "rs-flow/1", "id": .string(id), "slot": .string(slot.rawValue), "name": "試験", "rev": 1, "status": "active",
        "requires": ["vocab": "rs-flow-vocab/1"], "origin": ["kind": "copy"], "description": "", "params": .object(params),
        "steps": .array(steps), "changelog": [["rev": 1, "at": "2027-01-01T00:00:00+09:00", "by": "app", "reason": ""]], "parents": [],
    ]
}
func makeStep(_ sid: String = "S1", on event: String, _ changes: JSONObject = [:]) -> JSONValue {
    var o: JSONObject = [
        "sid": .string(sid), "title": "試験のステップ", "actor": "app", "on": ["event": .string(event)],
        "do": [["action": "mic.arm", "args": [:]]], "confirm": "auto", "repeat": "per_event", "origin": ["kind": "practice"],
    ]
    for member in changes.members { o[member.key] = member.value.isNull ? Optional<JSONValue>.none : member.value }
    return .object(o)
}
