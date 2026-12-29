import PDFKit
import UIKit
import VisionKit

/// 書類スキャン（§5.9）。1 枚なら画像、複数なら PDF にする。
@MainActor
public final class DocumentScanner: NSObject, @preconcurrency VNDocumentCameraViewControllerDelegate {
    public enum Scan: Sendable { case page(UIImage), document(Data, title: String) }
    private var onFinish: (@MainActor (Scan?) -> Void)?

    public static var isAvailable: Bool { VNDocumentCameraViewController.isSupported }

    public func present(from host: UIViewController, onFinish: @escaping @MainActor (Scan?) -> Void) {
        self.onFinish = onFinish
        let camera = VNDocumentCameraViewController()
        camera.delegate = self
        host.present(camera, animated: true)
    }

    public func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
        let pages = (0..<scan.pageCount).map { scan.imageOfPage(at: $0) }
        finish(controller, pages.count == 1 ? .page(pages[0]) : Self.pdf(pages).map { .document($0, title: scan.title) })
    }
    public func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { finish(controller, nil) }
    public func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: any Error) { finish(controller, nil) }

    private func finish(_ controller: UIViewController, _ result: Scan?) {
        let done = onFinish
        onFinish = nil
        controller.dismiss(animated: true, completion: nil)
        done?(result)
    }

    private static func pdf(_ images: [UIImage]) -> Data? {
        guard !images.isEmpty else { return nil }
        let document = PDFDocument()
        for (n, image) in images.enumerated() { if let page = PDFPage(image: image) { document.insert(page, at: n) } }
        return document.dataRepresentation()
    }
}
