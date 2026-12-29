import Foundation
import RSFormat
import RSObjectsCore
import UIKit
import UniformTypeIdentifiers

/// 外から来たもの（貼り付け・ドラッグ・写真・カメラ・ファイル。§5.7）。
public enum Incoming: Equatable, Sendable {
    /// 中身と拡張子
    case picture(Data, ext: String)
    case pdf(Data, name: String)
    case text(String)
    case link(URL)

    /// 受け取れる種類。先にあるものを優先する。
    private static let pictures: [UTType] = [.png, .jpeg, .heic, .gif, .tiff, .webP, .image]
    public static var acceptedTypes: [String] { (pictures + [.pdf, .url, .plainText]).map(\.identifier) }

    /// 項目ごとに 1 つ取り出す。受け取れないものは飛ばす。順番は保つ。
    @MainActor public static func read(_ providers: [NSItemProvider]) async -> [Incoming] {
        var out: [Incoming] = []
        for provider in providers { if let one = await read(provider) { out.append(one) } }
        return out
    }

    @MainActor private static func read(_ provider: NSItemProvider) async -> Incoming? {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        for wanted in pictures {
            guard let type = types.first(where: { $0.conforms(to: wanted) }), let data = await load(provider, type) else { continue }
            return picture(data, type)
        }
        if let type = types.first(where: { $0.conforms(to: .pdf) }), let data = await load(provider, type) { return .pdf(data, name: provider.suggestedName ?? "PDF") }
        if types.contains(where: { $0.conforms(to: .url) }), let data = await load(provider, .url), let url = URL(dataRepresentation: data, relativeTo: nil) { return .link(url) }
        // public.plain-text は文字コードが決まっていないので、UTF-8 と分かっているものを先に頼む。
        for type in [UTType.utf8PlainText, .plainText] where types.contains(where: { $0.conforms(to: type) }) {
            if let data = await load(provider, type), let text = String(data: data, encoding: .utf8), !text.isEmpty { return .text(text) }
        }
        return nil
    }

    @MainActor private static func load(_ provider: NSItemProvider, _ type: UTType) async -> Data? {
        await withCheckedContinuation { done in
            _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { @Sendable data, _ in done.resume(returning: data) }
        }
    }

    /// そのまま保存できる種類はそのまま、ほかは PNG に直す。
    public static func picture(_ data: Data, _ type: UTType) -> Incoming? {
        for (kept, ext) in [(UTType.png, "png"), (.jpeg, "jpg"), (.heic, "heic")] where type.conforms(to: kept) { return .picture(data, ext: ext) }
        return UIImage(data: data)?.pngData().map { .picture($0, ext: "png") }
    }
    /// カメラ・スキャンの絵。
    public static func photo(_ image: UIImage) -> Incoming? { image.jpegData(compressionQuality: 0.9).map { .picture($0, ext: "jpg") } }

    /// 絵のアセットの情報。絵として読めなければ nil。
    public static func info(_ data: Data, ext: String, sha256: String, source: String? = nil) -> AssetInfo? {
        guard let size = PictureFile.size(data) else { return nil }
        let mime = ["png": "image/png", "jpg": "image/jpeg", "heic": "image/heic"][ext]
        return AssetInfo(sha256: sha256, ext: ext, bytes: data.count, mime: mime, source: source, pixelWidth: size.width, pixelHeight: size.height)
    }
}
