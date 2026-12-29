import Foundation

/// `view/` の派生物（§4.15）: `sheet.pdf`・`sheet.md`・`thumb.png`。
///
/// 変更から 30 秒たったときと、アプリが裏に回るときに作り直す。生成物なので、途中で終わっても次に作り直せばよい。
public struct ViewFiles: Sendable {
    public let folder: URL
    public init(package: URL) { folder = package.appending(path: "view", directoryHint: .isDirectory) }

    /// 小さいものから書く。時間が足りずに取り消されても、書けた分は残る。
    public func write(_ sheet: ExportSheet, markdown: String, pdf name: String = "sheet.pdf", paging: SheetExporter.Paging = .a4, exporter: SheetExporter = SheetExporter()) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(markdown.utf8).write(to: folder.appending(path: "sheet.md"), options: .atomic)
        if let thumb = await exporter.thumbnail(sheet) { try thumb.write(to: folder.appending(path: "thumb.png"), options: .atomic) }
        try Task.checkCancellation()
        try await exporter.writePDF(sheet, paging: paging, to: folder.appending(path: name))
    }
}
