import Foundation
import RSFormat

/// パターンと差し込みの検証（§15.4.10）。形の検査（`Schema.validate`）に、語彙と照らす意味の検査を足す。
///
/// `.error` が 1 つでもあれば採用しない。`.warning` は、そのステップだけが止まるか、書き方が疑わしいもの。
public enum FlowValidate {
    /// ファイルの中身を検証する。
    public static func check(_ json: JSONValue) -> [Issue] {
        let shape = Schema.validate(json, kind: .flow)
        guard !shape.contains(where: { $0.severity == .error }) else { return shape }
        do {
            return shape + check(try FlowPattern(json: json))
        } catch {
            return shape + [Issue(path: error.path, message: error.message)]
        }
    }

    public static func check(_ data: Data) -> [Issue] {
        do { return check(try JSONValue(parsing: data)) } catch { return [Issue(path: "", message: "JSON として読めない: \(error)")] }
    }

    /// 意味の検査。
    public static func check(_ pattern: FlowPattern) -> [Issue] {
        guard FlowVocab.supports(pattern.vocab) else {
            // 中身は新しい語彙で書かれているので照らせない。読み取り専用にする（`FlowLibrary.isUsable`）。
            return [Issue(.warning, path: "requires.vocab", message: "このアプリの知らない語彙なので、読み取り専用にする: \(pattern.vocab)")]
        }
        var checker = Checker(pattern)
        checker.run()
        return checker.issues
    }

    /// 差し込みの検証。`pattern` は、すでに有効な差し込みを重ねた後のもの（`FlowDefinition.pattern`）。
    public static func check(_ edits: [FlowEdit], on pattern: FlowPattern) -> [Issue] {
        guard !edits.isEmpty else { return [Issue(path: "edits", message: "編集が無い")] }
        var overlay = FlowOverlay(pattern)
        var issues: [Issue] = []
        for (i, edit) in edits.enumerated() {
            if case .insert(_, let step) = edit, !FlowEdit.isUserStepID(step.sid) {
                issues.append(Issue(path: "edits[\(i)].step.sid", message: "足すステップの sid は u-<番号> の形にする: \(step.sid)"))
            }
            if case .insert(_, let step) = edit {
                issues += Schema.validateFlowStep(step.json, path: "edits[\(i)].step")
            }
            do { try overlay.apply(edit) } catch {
                issues.append(Issue(path: "edits[\(i)]" + (error.path.isEmpty ? "" : "." + error.path), message: error.message))
            }
        }
        // もとのパターンにあった問題は、差し込みのせいではない。
        let before = Set(errors(of: FlowOverlay(pattern)).map(\.description))
        return issues + errors(of: overlay).filter { !before.contains($0.description) }
    }

    /// 差し込みを重ねた結果にある問題（`.error` だけ）。
    static func errors(of overlay: FlowOverlay) -> [Issue] {
        var issues: [Issue] = []
        var result = overlay.pattern
        for member in overlay.parameters.members {
            if let base = result.params[member.key], base.typeName != member.value.typeName,
                base.doubleValue == nil || member.value.doubleValue == nil
            {
                issues.append(Issue(path: "params.\(member.key)", message: "既定値と型が違う（\(base.typeName) と \(member.value.typeName)）"))
            }
            // 段ごとの値より強いので、段の値も同じにして照らす。
            result.params[member.key] = member.value
            for i in result.phases.indices where result.phases[i].params[member.key] != nil { result.phases[i].params[member.key] = member.value }
        }
        issues += Schema.validate(result.json, kind: .flow)
        issues += check(result)
        return issues.filter { $0.severity == .error }
    }

    /// 知らない操作を使っているので止めるステップと、その理由。ほかのステップは動かす。
    public static func suspendedSteps(of pattern: FlowPattern) -> [String: String] {
        var out: [String: String] = [:]
        for step in pattern.steps {
            let unknown = step.actions.map(\.name).filter { FlowVocab.action($0) == nil }
            if !unknown.isEmpty { out[step.sid] = "このアプリの知らない操作: " + unknown.joined(separator: "、") }
        }
        return out
    }

    /// ステップのきっかけの事象が持つ引数。`step.ended` は、終わったステップを始めた事象の引数を引き継ぐ（§15.4.4）。
    static func parameters(of step: FlowStep, in steps: [String: FlowStep], visited: Set<String> = []) -> [String: FlowVocab.ValueType] {
        var out: [String: FlowVocab.ValueType] = [:]
        if step.on.event == "step.ended", let sid = step.on.filter["sid"]?.stringValue, let previous = steps[sid], !visited.contains(sid) {
            out = parameters(of: previous, in: steps, visited: visited.union([step.sid]))
        }
        for parameter in FlowVocab.event(step.on.event)?.parameters ?? [] { out[parameter.name] = parameter.type }
        return out
    }
}

private struct Checker {
    let pattern: FlowPattern
    let steps: [String: FlowStep]
    var issues: [Issue] = []

    init(_ pattern: FlowPattern) {
        self.pattern = pattern
        steps = Dictionary(pattern.steps.map { ($0.sid, $0) }, uniquingKeysWith: { a, _ in a })
    }

    private mutating func error(_ path: String, _ message: String) { issues.append(Issue(path: path, message: message)) }
    private mutating func warn(_ path: String, _ message: String) { issues.append(Issue(.warning, path: path, message: message)) }

    mutating func run() {
        if let last = pattern.changelog.last?["rev"]?.intValue, last != pattern.rev {
            error("changelog", "最後の版（\(last)）が rev（\(pattern.rev)）と違う")
        }
        checkPhases()
        var seen: Set<String> = []
        for (i, step) in pattern.steps.enumerated() {
            if !seen.insert(step.sid).inserted { error("steps[\(i)].sid", "同じ sid が 2 つある: \(step.sid)") }
            check(step, "steps[\(i)]")
        }
    }

    private mutating func checkPhases() {
        if pattern.slot != .lap, !pattern.phases.isEmpty { error("phases", "段を持てるのは lap の区分だけ") }
        var ids: Set<String> = [], kinds: Set<String> = []
        for (i, phase) in pattern.phases.enumerated() {
            if !ids.insert(phase.id).inserted { error("phases[\(i)].id", "同じ段が 2 つある: \(phase.id)") }
            if let kind = phase.lapKind {
                if !kinds.insert(kind).inserted { error("phases[\(i)].lap_kind", "同じ周回の種類が 2 つの段にある: \(kind)") }
            } else {
                error("phases[\(i)].lap_kind", "段には、対応する周回の種類が要る")
            }
            for member in phase.params.members {
                let path = "phases[\(i)].params.\(member.key)"
                guard let base = pattern.params[member.key] else {
                    error(path, "パターンの params に無い引数")
                    continue
                }
                if base.typeName != member.value.typeName, base.doubleValue == nil || member.value.doubleValue == nil {
                    error(path, "既定値と型が違う（\(base.typeName) と \(member.value.typeName)）")
                }
            }
        }
    }

    private mutating func check(_ step: FlowStep, _ path: String) {
        if let phase = step.phase, !pattern.phases.contains(where: { $0.id == phase }) {
            error(path + ".phase", "無い段を指している: \(phase)")
        }
        let start = FlowValidate.parameters(of: step, in: steps)

        // きっかけ。まだ始まっていないので `$start` は使えない。
        check(step.on, path + ".on", available: start, start: nil)
        if let condition = step.condition {
            check(condition, path + ".if", event: start, start: start)
        }
        checkActions(step, path, start: start)

        for (i, trigger) in step.doneOn.enumerated() {
            let at = "\(path).done_on[\(i)]"
            var available = Dictionary((FlowVocab.event(trigger.event)?.parameters ?? []).map { ($0.name, $0.type) }, uniquingKeysWith: { a, _ in a })
            if trigger.event == "step.ended", let sid = trigger.filter["sid"]?.stringValue, let other = steps[sid] {
                available.merge(FlowValidate.parameters(of: other, in: steps)) { a, _ in a }
            }
            check(trigger, at, available: available, start: start)
        }

        // 担い手と確かめ方の組み合わせ。
        switch step.confirm {
        case .none:
            if !step.actions.isEmpty { error(path + ".confirm", "none は記録だけなので、do を持てない") }
            if step.actor != .user { error(path + ".confirm", "none はユーザーのステップにだけ使える") }
        case .chip where step.offer == nil:
            error(path + ".offer", "チップには offer（文言と場所）が要る")
        default:
            if step.actions.isEmpty, step.actor != .user { error(path + ".do", "アプリか LLM のステップには操作が要る") }
        }
        if step.actor != .user, !step.doneOn.isEmpty { error(path + ".done_on", "done_on はユーザーのステップにだけ使える") }
        if step.actor == .app, let costly = step.actions.first(where: { FlowVocab.action($0.name)?.isCostly == true }) {
            error(path + ".actor", "費用のかかる操作（\(costly.name)）を含むステップの担い手は llm")
        }

        // 実例の単位を決める材料が、きっかけの事象にあるか。
        let needs: [String]
        switch step.repeats {
        case .once, .perLap, .perEvent: needs = []
        case .perChapter: needs = ["chapter_id", "rid"]
        case .perRegionEdition: needs = ["rid"]
        case .perThread: needs = ["thread"]
        }
        if !needs.isEmpty, FlowVocab.event(step.on.event) != nil, !needs.contains(where: { start[$0] != nil }) {
            error(path + ".repeat", "\(step.repeats.rawValue) で数えるには、\(step.on.event) に \(needs.joined(separator: " か ")) が要る")
        }
    }

    private mutating func check(
        _ trigger: FlowTrigger, _ path: String, available: [String: FlowVocab.ValueType], start: [String: FlowVocab.ValueType]?
    ) {
        guard FlowVocab.event(trigger.event) != nil else { return error(path + ".event", "語彙に無い事象: \(trigger.event)") }
        for member in trigger.filter.members {
            let at = path + ".where." + member.key
            guard let type = available[member.key] else {
                error(at, "\(trigger.event) に無い引数")
                continue
            }
            var value = member.value
            if let object = value.objectValue {
                guard object.count == 1, let other = object["ne"] else {
                    error(at, "値は、決まった値・$start.…・{\"ne\": 値} のどれか")
                    continue
                }
                value = other
            }
            if let name = value.variableNames.first {
                guard name.hasPrefix("start.") else {
                    error(at, "where で使える変数は $start.… だけ: $\(name)")
                    continue
                }
                guard let start else {
                    error(at, "きっかけの where では、まだ $start.… が無い")
                    continue
                }
                guard let given = start[String(name.dropFirst("start.".count))] else {
                    error(at, "始めた事象に無い引数: $\(name)")
                    continue
                }
                if !type.accepts(type: given) { error(at, "型が合わない: $\(name)") }
            } else if !type.accepts(value) {
                error(at, "型が合わない値")
            }
        }
        if trigger.event == "step.ended", let sid = trigger.filter["sid"]?.stringValue, steps[sid] == nil {
            error(path + ".where.sid", "無いステップを指している: \(sid)")
        }
    }

    private mutating func check(
        _ condition: FlowCondition, _ path: String, event: [String: FlowVocab.ValueType], start: [String: FlowVocab.ValueType]
    ) {
        for name in condition.operands.flatMap(\.variableNames) { _ = type(of: name, path, event: event, start: start) }
        checkComparisons(condition, path, event: event, start: start)
    }

    /// 決して成り立たない比べ方（型の違うもの、列挙に無い値）を見つける。
    private mutating func checkComparisons(
        _ condition: FlowCondition, _ path: String, event: [String: FlowVocab.ValueType], start: [String: FlowVocab.ValueType]
    ) {
        switch condition {
        case .all(let list), .any(let list): for c in list { checkComparisons(c, path, event: event, start: start) }
        case .not(let c): checkComparisons(c, path, event: event, start: start)
        case .compare(let op, let a, let b):
            func typed(_ value: JSONValue) -> FlowVocab.ValueType? {
                if case .string(let s) = value, s.hasPrefix("$") { return lookup(String(s.dropFirst()), event: event, start: start) }
                return FlowVocab.ValueType(of: value)
            }
            switch op {
            case .eq, .ne:
                guard let x = typed(a), let y = typed(b) else { return }
                if !x.accepts(type: y), !y.accepts(type: x) { error(path, "比べられない値どうし: \(op.rawValue)") }
            case .gte, .lte:
                if a.isNull || b.isNull { return error(path, "大きさを比べられない値: null") }
                guard let x = typed(a), let y = typed(b) else { return }
                let ordered = FlowVocab.ValueType.number.accepts(type: x) && FlowVocab.ValueType.number.accepts(type: y)
                    || FlowVocab.ValueType.string.accepts(type: x) && FlowVocab.ValueType.string.accepts(type: y)
                if !ordered { error(path, "大きさを比べられない値どうし: \(op.rawValue)") }
            case .in:
                guard let options = b.arrayValue else { return error(path, "in の右には配列を書く") }
                guard let x = typed(a) else { return }
                if options.compactMap(typed).contains(where: { !x.accepts(type: $0) }) { error(path, "比べられない値: in") }
            }
        }
    }

    private mutating func checkActions(_ step: FlowStep, _ path: String, start: [String: FlowVocab.ValueType]) {
        var known: [FlowVocab.Action] = []
        for (i, call) in step.actions.enumerated() {
            let at = "\(path).do[\(i)]"
            guard let action = FlowVocab.action(call.name) else {
                warn(at + ".action", "このアプリの知らない操作なので、このステップを止める: \(call.name)")
                continue
            }
            known.append(action)
            for parameter in action.parameters {
                guard let value = call.args[parameter.name] else {
                    error("\(at).args.\(parameter.name)", "必須の引数が無い")
                    continue
                }
                check(value, for: parameter.type, "\(at).args.\(parameter.name)", start: start)
            }
            for key in call.args.keys where action.type(of: key) == nil { error("\(at).args.\(key)", "\(call.name) に無い引数") }
        }
        for (i, option) in (step.offer?.options ?? []).enumerated() {
            for member in option.args.members {
                let at = "\(path).offer.options[\(i)].args.\(member.key)"
                guard let type = known.compactMap({ $0.type(of: member.key) }).first else {
                    if known.count == step.actions.count { error(at, "どの操作にも無い引数") }
                    continue
                }
                check(member.value, for: type, at, start: start)
            }
        }
    }

    private mutating func check(_ value: JSONValue, for type: FlowVocab.ValueType, _ path: String, start: [String: FlowVocab.ValueType]) {
        if case .string(let s) = value, s.hasPrefix("$") {
            guard let given = self.type(of: String(s.dropFirst()), path, event: start, start: start) else { return }
            if s.hasPrefix("$params.") {
                // 引数は値が決まっているので、値そのものを照らす（段ごとの値も）。
                let key = String(s.dropFirst("$params.".count))
                let values = [pattern.params[key]] + pattern.phases.map { $0.params[key] }
                if values.contains(where: { $0.map { !type.accepts($0) } ?? false }) { error(path, "引数の値が合わない: \(s)") }
            } else if !type.accepts(type: given) {
                error(path, "型が合わない: \(s)")
            }
            return
        }
        for name in value.variableNames { _ = self.type(of: name, path, event: start, start: start) }
        if !type.accepts(value) { error(path, "型が合わない値") }
    }

    /// 変数の型。使えない名前なら問題を足して nil。
    private mutating func type(
        of name: String, _ path: String, event: [String: FlowVocab.ValueType], start: [String: FlowVocab.ValueType]
    ) -> FlowVocab.ValueType? {
        if let known = lookup(name, event: event, start: start) {
            // その事象から、どのリージョン・スレッドのことかが決まらない変数は、いつも null になる。
            for (prefix, key) in [("region.", "rid"), ("thread.", "thread")] where name.hasPrefix(prefix) && event[key] == nil {
                error(path, "$\(name) は、\(key) を持つ事象でだけ使える")
                return nil
            }
            return known
        }
        if name.hasPrefix("params."), pattern.params[String(name.dropFirst("params.".count))] != nil { return .nullable(.string) }
        if name.hasPrefix("event.") || name.hasPrefix("start.") {
            error(path, "きっかけの事象に無い引数: $\(name)")
        } else if name.hasPrefix("params.") {
            error(path, "既定値の無い引数: $\(name)")
        } else {
            error(path, "語彙に無い変数: $\(name)")
        }
        return nil
    }

    private func lookup(
        _ name: String, event: [String: FlowVocab.ValueType], start: [String: FlowVocab.ValueType]
    ) -> FlowVocab.ValueType? {
        if name.hasPrefix("event.") { return event[String(name.dropFirst("event.".count))] }
        if name.hasPrefix("start.") { return start[String(name.dropFirst("start.".count))] }
        if name.hasPrefix("params.") {
            let key = String(name.dropFirst("params.".count))
            // 引数は後から上書きされるので、文字列は「何かの文字列」としてだけ見る。
            switch pattern.params[key].flatMap(FlowVocab.ValueType.init(of:)) {
            case .oneOf?: return .string
            case let type: return type
            }
        }
        return FlowVocab.variables.first { $0.name == name }?.type
    }
}
