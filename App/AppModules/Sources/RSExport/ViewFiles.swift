import Foundation

/// `view/` の派生物（§4.15）: `sheet.pdf`・`sheet.md`・`thumb.png`。
///
/// 変更から 30 秒たったときと、アプリが裏に回るときに作り直す。生成物なので、途中で終わっても次に作り直せばよい。
public struct ViewFiles: Sendable {
    /// 書く先（ファイルの名前と中身）。シートを持つ側が、正本と同じ道で保存場所へ移す
    public let save: @Sendable (String, Data) async throws -> Void
    public init(save: @escaping @Sendable (String, Data) async throws -> Void) { self.save = save }

    /// 小さいものから書く。時間が足りずに取り消されても、書けた分は残る。
    public func write(_ sheet: ExportSheet, markdown: String, pdf name: String = "sheet.pdf", paging: SheetExporter.Paging = .a4, exporter: SheetExporter = SheetExporter()) async throws {
        try await save("sheet.md", Data(markdown.utf8))
        if let thumb = await exporter.thumbnail(sheet) { try await save("thumb.png", thumb) }
        try Task.checkCancellation()
        let draft = FileManager.default.temporaryDirectory.appending(path: "view-" + UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: draft) }
        try await exporter.writePDF(sheet, paging: paging, to: draft)
        try await save(name, Data(contentsOf: draft, options: .mappedIfSafe))
    }
}
