import struct MaterialLabKit.LibraryPreset
import SwiftUI
import UIKit
import XCTest
@testable import MaterialCapture

/// Renders key screens offscreen (a test-host window snapshot) at iPhone 17 Pro size, in both appearances and at a large
/// accessibility text size, for review. PNGs go to $SCREENS_DIR (TEST_RUNNER_SCREENS_DIR) or the temporary folder.
/// RealityKit, camera and other UIKit-backed views render blank here; the layout, type and text are what is checked.
@MainActor
final class ScreenRenderTests: XCTestCase {
    private let width: CGFloat = 402

    func testRenderReviewLibraryAndEmptyStates() async throws {
        let store = CaptureStore(libraryDirectory: FileManager.default.temporaryDirectory
            .appending(path: "screens-\(UUID().uuidString)", directoryHint: .isDirectory))
        let link = MacLinkStore()
        // Empty review screen.
        try render("review-empty", height: 874) {
            NavigationStack { MaterialReviewView(store: store, link: link, selectTab: { _ in }) }
        }
        let received = await store.receive(origin: .files, data: try XCTUnwrap(bricks(size: 512).pngData()),
                                           fileName: "red_brick.png")
        XCTAssertTrue(received)
        store.semanticLabel = "Red brick"
        store.category = "masonry"
        store.resolution = 512
        // The Flat prior shows the no-relief hint.
        store.recipe = store.recipe.applyingPreset(.flat)
        await store.derive()
        XCTAssertTrue(store.hasExportableMaps, store.errorMessage ?? "Derivation failed")
        for (suffix, scheme, size) in variants {
            try render("review-flat-\(suffix)", height: 874, pages: 4, scheme: scheme, type: size) {
                NavigationStack { MaterialReviewView(store: store, link: link, selectTab: { _ in }) }
            }
        }
        store.applyLibraryPreset(try XCTUnwrap(LibraryPreset.named("red-brick")))
        await store.derive()
        for (suffix, scheme, size) in variants {
            try render("review-\(suffix)", height: 874, pages: 4, scheme: scheme, type: size) {
                NavigationStack { MaterialReviewView(store: store, link: link, selectTab: { _ in }) }
            }
            try render("library-\(suffix)", height: 874, scheme: scheme, type: size) {
                LibraryView(store: store)
            }
        }
    }

    private var variants: [(String, ColorScheme, DynamicTypeSize)] {
        [("light", .light, .large), ("dark", .dark, .large), ("ax3", .light, .accessibility3)]
    }

    /// Hosts the view in a window of the test host (inside the headless simulator; nothing is shown on the Mac) and
    /// snapshots it. ImageRenderer cannot render these screens: their tasks and scroll readers trap in it.
    private func render(_ name: String, height: CGFloat, pages: Int = 1, scheme: ColorScheme = .light,
                        type: DynamicTypeSize = .large, @ViewBuilder _ content: () -> some View) throws {
        let view = content()
            .environment(\.dynamicTypeSize, type)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: height)
        window.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
        let host = UIHostingController(rootView: view)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        let folder = ProcessInfo.processInfo.environment["SCREENS_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory.appending(path: "screens", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Later pages scroll the screen's main vertical scroll view down by most of a screen each.
        let scroll = pages > 1 ? Self.scrollViews(in: window).max { $0.contentSize.height < $1.contentSize.height } : nil
        for page in 0..<pages {
            if page > 0 {
                guard let scroll else { break }
                let maxY = max(0, scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height)
                if scroll.contentOffset.y >= maxY - 1 { break }
                let y = min(maxY, CGFloat(page) * (height - 160) - scroll.adjustedContentInset.top)
                scroll.setContentOffset(CGPoint(x: 0, y: y), animated: false)
                RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let url = folder.appending(path: pages > 1 ? "\(name)-\(page + 1).png" : "\(name).png")
            try XCTUnwrap(image.pngData()).write(to: url)
            print("SCREEN \(url.path)")
        }
    }

    private static func scrollViews(in view: UIView) -> [UIScrollView] {
        var found: [UIScrollView] = []
        if let scroll = view as? UIScrollView, scroll.contentSize.height > scroll.bounds.height { found.append(scroll) }
        for child in view.subviews { found += scrollViews(in: child) }
        return found
    }

    private func bricks(size: Int) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format).image { context in
            UIColor(red: 0.78, green: 0.74, blue: 0.66, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: size, height: size))
            let rowHeight = size / 8, brickWidth = size / 4, joint = max(2, size / 64)
            for row in 0..<8 {
                let offset = row.isMultiple(of: 2) ? 0 : brickWidth / 2
                for column in -1..<5 {
                    let shade = 0.5 + 0.08 * Double((row * 7 + column * 3) % 5) / 4
                    UIColor(red: shade + 0.1, green: shade * 0.45, blue: shade * 0.32, alpha: 1).setFill()
                    context.fill(CGRect(x: column * brickWidth + offset + joint / 2, y: row * rowHeight + joint / 2,
                                        width: brickWidth - joint, height: rowHeight - joint))
                }
            }
        }
    }
}
