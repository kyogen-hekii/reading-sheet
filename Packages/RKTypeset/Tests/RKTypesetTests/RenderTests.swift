import XCTest
@testable import RKTypeset

final class RenderTests: XCTestCase {
    /// `RK_SVG=<フォルダ>` を付けたときだけ、見本を SVG に書き出す（目で確かめるため）。
    func testRenderSamples() throws {
        guard let dir = ProcessInfo.processInfo.environment["RK_SVG"] else { throw XCTSkip("RK_SVG が無い") }
        let d = try all20()
        func out(_ name: String, _ l: RegionLayout) throws { try svg(l).write(toFile: "\(dir)/\(name).svg", atomically: true, encoding: .utf8) }
        try out("w595", layout(d, resources: sampleResources))
        try out("w480", layout(d, width: 480, resources: sampleResources))
        try out("focus", focusLayout(d.sections[0], width: 744, resources: sampleResources))
    }
}
