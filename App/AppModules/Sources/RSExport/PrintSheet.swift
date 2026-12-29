import UIKit

/// 印刷（AirPrint）と共有シート。
@MainActor
public enum PrintSheet {
    public static func print(_ pdf: URL, title: String) {
        guard UIPrintInteractionController.isPrintingAvailable else { return }
        let info = UIPrintInfo.printInfo()
        info.jobName = title
        info.outputType = .general
        let controller = UIPrintInteractionController.shared
        controller.printInfo = info
        controller.printingItem = pdf
        _ = controller.present(animated: true, completionHandler: nil)
    }

    public static func share(_ items: [Any], from host: UIViewController, at source: UIView) {
        let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = source
        sheet.popoverPresentationController?.sourceRect = source.bounds
        host.present(sheet, animated: true)
    }
}
