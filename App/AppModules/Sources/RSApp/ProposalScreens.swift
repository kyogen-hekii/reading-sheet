import RKBible
import RSAppCore
import RSAppLink
import RSCanvasCore
import UIKit

private let lapNames = ["pass": "通し", "deepen": "詰め", "reharvest": "刈り直し"]

extension Proposal {
    fileprivate func name(_ patterns: [String: String]) -> String {
        switch target {
        case .pattern: patterns[targetId] ?? targetId
        case .skill: targetId == "akapen" ? "赤ペンの読み方" : "組版の規則"
        case .marks: "印「\(targetId)」"
        }
    }
    fileprivate var fieldTitle: String {
        switch change.field {
        case .name: "名前"; case .description: "説明"; case .signals: "手がかり"; case .lapKinds: "いつ使うか"; case .skeleton: "骨格"; case .status: "状態"; case .rule: "規則を足す"; case .text: "本文"; case .meaning: "印の意味"
        }
    }
    fileprivate var value: String {
        switch change.field {
        case .lapKinds: change.texts.map { lapNames[$0] ?? $0 }.joined(separator: "・")
        case .status: change.texts.map { Pattern.Status(rawValue: $0)?.title ?? $0 }.joined()
        default: change.texts.joined(separator: "、")
        }
    }
}

extension SheetViewController {
    /// まだ決めていない改訂の提案（§7.8・§7.9）。Claude の用意ができていなければ空。
    func openProposals() async -> [Proposal] { (try? await services.assistant.openProposals()) ?? [] }
    func rows(_ proposals: [Proposal], _ names: [String: String], open: @escaping @MainActor (Proposal) -> Void) -> [Row] {
        proposals.map { p in Row("\(p.name(names))：\(p.fieldTitle)", p.reason, symbol: "lightbulb", accessory: .open) { open(p) } }
    }
    /// 運び方のチップから。
    func showProposal(_ id: String) async -> Bool {
        guard let p = await openProposals().first(where: { $0.id == id }) else { return false }
        presentSheet(ProposalController(self, p, await patternNames()))
        return true
    }
}

/// 改訂の提案 1 件。前と後を見て、承認するか却下する。
final class ProposalController: ListController {
    private weak var host: SheetViewController?
    private let proposal: Proposal, names: [String: String]
    private var before: UIImage?, after: UIImage?
    private var isDeciding = false

    init(_ host: SheetViewController, _ proposal: Proposal, _ names: [String: String]) {
        self.host = host; self.proposal = proposal; self.names = names
        super.init(title: "改訂の提案")
        make = { [weak self] in self?.sections() ?? [] }
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }

    override func viewDidLoad() {
        super.viewDidLoad()
        guard let host, proposal.change.field == .skeleton else { return }
        Task { [self] in
            guard let found = try? await host.services.assistant.skeletons(proposal) else { return }
            before = await host.picture(of: host.document.composer.preview(found.before), limit: 2400)
            after = await host.picture(of: host.document.composer.preview(found.after), limit: 2400)
            reload()
        }
    }
    private func picture(_ title: String, _ image: UIImage?) -> Row? {
        image.map { image in
            Row(title, accessory: .open) { [weak self] in self?.navigationController?.pushViewController(PictureController(title, image), animated: true) }.with { $0.picture = { image } }
        }
    }
    private func sections() -> [RowSection] {
        var change = [Row(proposal.name(names), proposal.reason).with { $0.isHeading = true }, Row("変えるところ", accessory: .value(proposal.fieldTitle))]
        if !proposal.value.isEmpty { change.append(Row("新しい内容", proposal.value)) }
        if !proposal.evidence.isEmpty { change.append(Row("もとになった直し", accessory: .value("\(proposal.evidence.count) 件"))) }
        change += [picture("いまの骨格", before), picture("変えた後の骨格", after)].compactMap { $0 }
        return [RowSection(change), RowSection(footer: "承認すると、次の清書から使われます。決めないで閉じれば、提案のまま残ります", [
            Row("承認する", symbol: "checkmark.circle") { [weak self] in self?.decide(true) }, Row("却下する", symbol: "xmark.circle") { [weak self] in self?.decide(false) },
        ])]
    }
    private func decide(_ approve: Bool) {
        guard !isDeciding, let host else { return }
        isDeciding = true
        Task { [self] in
            do {
                try await host.services.assistant.decide(proposal.id, approve: approve)
                if host.panelState.tab == .patterns { host.showPatternTab() }
                host.toast(approve ? "承認しました。次の清書から使います" : "却下しました")
                if let nav = navigationController, nav.viewControllers.first !== self { nav.popViewController(animated: true) } else { dismiss(animated: true) }
            } catch { isDeciding = false; tell("決められませんでした", Assistant.describe(error)) }
        }
    }
}
