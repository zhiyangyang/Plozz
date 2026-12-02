#if os(iOS)
import CoreImage
import CoreModels
import CoreUI
import FeatureAuth
import FeatureSettings
import SwiftUI
import UIKit
import Vision
import XCTest
@testable import AppShelliOS

private struct SettingsLanguageScopeProbe: View {
    @Environment(\.locale) private var locale
    let update: (String?) -> Void

    var body: some View {
        Color.clear.frame(height: 1)
            .onChange(of: locale, initial: true) { _, value in
                update(value.language.languageCode?.identifier)
            }
    }
}

@MainActor
final class SettingsPresentationTests: XCTestCase {
    private var capturedImages: [CGImage] = []

    func testLanguagePickerUsesAppOwnedModelWithoutAnInheritedEnvironment() async throws {
        let suite = "SettingsLanguage-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppLanguageSettingsStore(defaults: defaults)
        store.save(.explicit("en"))
        let language = AppLanguageSettingsModel(store: store)
        let app = PlozziOSAppModel(appLanguage: language)
        XCTAssertTrue(app.appLanguage === language)

        let deadline = ContinuousClock.now + .seconds(5)
        while !UIApplication.shared.connectedScenes.contains(where: { $0.activationState == .foregroundActive }),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        var observedLanguage: String?
        window.rootViewController = UIHostingController(rootView:
            VStack {
                AppLanguageScope(model: app.appLanguage) {
                    SettingsLanguageScopeProbe { observedLanguage = $0 }
                }
                // Deliberately outside the scope: Settings can be hosted separately.
                List { PlozziOSSettingsLanguagePicker(appLanguage: app.appLanguage) }
            }
            .environment(\.locale, Locale(identifier: "en_US"))
        )
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        for code in ["en", "de"] {
            app.appLanguage.language = .explicit(code)
            try await waitForHostedLayout(window)
            let text = try recognizedText(in: window, name: "settings-language-\(code)")
            XCTAssertTrue(text.contains(try XCTUnwrap(language.language.endonym)), text)
            XCTAssertEqual(observedLanguage, code)
            XCTAssertEqual(store.load(), .explicit(code))
        }
        app.appLanguage.language = .system
        try await waitForHostedLayout(window)
        XCTAssertEqual(observedLanguage, "en")
        XCTAssertEqual(store.load(), .system)
    }

    func testCategoryTitlesAlignIncludingScreensAndNavigation() throws {
        for (width, textSize) in [(320.0, DynamicTypeSize.large), (390.0, .accessibility3), (500.0, .large)] {
            let renderer = ImageRenderer(content:
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(ProfileSettingsCategory.allCases) { category in
                        PlozziOSSettingsCategoryLabel(
                            category: category, accounts: [], isAccountIncluded: { _ in true }
                        )
                        .frame(width: width, height: 180, alignment: .leading)
                    }
                }
                .labelStyle(SettingsIconLabelStyle())
                .environment(\.themePalette, .dark)
                .environment(\.colorScheme, .dark)
                .environment(\.locale, Locale(identifier: "en_US"))
                .environment(\.dynamicTypeSize, textSize)
                .background(Color.black)
            )
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.cgImage)
            let attachment = XCTAttachment(image: UIImage(cgImage: image))
            attachment.name = "Settings category alignment \(width) \(textSize)"
            attachment.lifetime = .keepAlways
            add(attachment)
            var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
            try pixels.withUnsafeMutableBytes { buffer in
                let context = try XCTUnwrap(CGContext(
                    data: buffer.baseAddress, width: image.width, height: image.height,
                    bitsPerComponent: 8, bytesPerRow: image.width * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
                ))
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            let iconColumnWidth = UIFontMetrics(forTextStyle: .body).scaledValue(
                for: SettingsRowMetrics.iconColumnWidth,
                compatibleWith: UITraitCollection(preferredContentSizeCategory:
                    textSize == .accessibility3 ? .accessibilityExtraLarge : .large)
            )
            let titles = try ["Playback", "Subtitles", "Libraries", "Downloads",
                              "Appearance", "Screens", "Language"].enumerated().map { index, title in
                // Recognize each row at native resolution rather than downsampling the tall category list.
                let rowTop = index * 180
                let row = try XCTUnwrap(image.cropping(to: CGRect(x: 0, y: rowTop, width: image.width, height: 180)))
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["en-US"]
                try VNImageRequestHandler(cgImage: row).perform([request])
                let result = try XCTUnwrap(request.results?.first {
                    $0.topCandidates(1).first?.string.contains(title) == true
                }, "Missing category \(title)")
                let candidate = try XCTUnwrap(result.topCandidates(1).first)
                let range = try XCTUnwrap(candidate.string.range(of: title))
                let bounds = try XCTUnwrap(candidate.boundingBox(for: range)).boundingBox
                let top = max(0, rowTop + Int((1 - bounds.maxY) * 180) - 2)
                let bottom = min(image.height, rowTop + Int((1 - bounds.minY) * 180) + 2)
                // Measure title ink, excluding the independently centered icon column.
                let leading = try XCTUnwrap((Int(iconColumnWidth)..<image.width).first { x in
                    (top..<bottom).contains { y in
                        let offset = (y * image.width + x) * 4
                        return pixels[offset] > 230 && pixels[offset + 1] > 230 && pixels[offset + 2] > 230
                    }
                })
                return CGFloat(leading)
            }
            let leading = try XCTUnwrap(titles.first)
            for title in titles {
                XCTAssertEqual(title, leading, accuracy: 3, "All category titles must share one leading column.")
            }
        }
    }

    func testCompactSettingsUsesNativeLargeTitle() async throws {
        let model = PlozziOSAppModel()
        let originalTheme = model.settings.theme.theme
        model.settings.theme.theme = .dark
        defer { model.settings.theme.theme = originalTheme }
        let deadline = ContinuousClock.now + .seconds(5)
        while !UIApplication.shared.connectedScenes.contains(where: { $0.activationState == .foregroundActive }),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        for (size, textSize) in [
            (CGSize(width: 320, height: 568), DynamicTypeSize.large),
            (CGSize(width: 390, height: 844), .large),
            (CGSize(width: 440, height: 956), .large),
            (CGSize(width: 390, height: 844), .accessibility3)
        ] {
            window.frame = CGRect(origin: .zero, size: size)
            window.rootViewController = UIHostingController(rootView:
                PlozziOSSettingsView(appModel: model, onClose: {}, systemColorScheme: .dark)
                    .environment(\.horizontalSizeClass, .compact)
                    .environment(\.dynamicTypeSize, textSize)
                    .environment(\.locale, Locale(identifier: "en_US"))
            )
            window.makeKeyAndVisible()
            try await waitForHostedLayout(window)
            let host = try XCTUnwrap(window.rootViewController)
            let bar = try XCTUnwrap(navigationBar(in: window))
            XCTAssertEqual(bar.topItem?.title, "Settings")
            XCTAssertGreaterThan(bar.bounds.height, 64, "Settings must use a native large title at rest.")
            let largeTitle = try settingsTitleFrame(in: window, name: "settings-large-\(Int(size.width))-\(textSize)")
            XCTAssertLessThan(largeTitle.minX, 32, "The native large title must sit on the leading edge.")
            XCTAssertGreaterThan(largeTitle.minX, 8)
            let scroll = try XCTUnwrap(scrollViews(in: window).first)
            XCTAssertLessThanOrEqual(scroll.contentSize.width, scroll.bounds.width + 1)
            scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentOffset.y + 300), animated: false)
            try await waitForHostedLayout(window)
            // The compact search field is a fixed content header, so the large
            // title remains resident while the list scrolls beneath it.
            XCTAssertEqual(bar.topItem?.title, "Settings")
            XCTAssertFalse(descendants(host.view).compactMap { $0 as? UITextField }
                .filter { $0.placeholder == "Search settings" || $0.accessibilityLabel == "Search settings" }
                .isEmpty)
        }
    }

    private func settingsTitleFrame(in window: UIWindow, name: String) throws -> CGRect {
        _ = try recognizedText(in: window, name: name)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: XCTUnwrap(capturedImages.last)).perform([request])
        let label = try XCTUnwrap(request.results?.first { $0.topCandidates(1).first?.string == "Settings" })
        let bounds = label.boundingBox
        return CGRect(
            x: bounds.minX * window.bounds.width, y: (1 - bounds.maxY) * window.bounds.height,
            width: bounds.width * window.bounds.width, height: bounds.height * window.bounds.height
        )
    }

    private func navigationBar(in view: UIView) -> UINavigationBar? {
        if let bar = view as? UINavigationBar { return bar }
        return view.subviews.lazy.compactMap { self.navigationBar(in: $0) }.first
    }

    private func descendants(_ view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap(descendants)
    }

    func testUpdateDialogShowsDiscordJoinButtonWithoutQRCodeOnPhoneAndPad() async throws {
        let suite = "ReleaseNotesCommunity.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ReleaseNotesStore(defaults: defaults)
        let catalog = try ReleaseNotesCatalog.load()
        let detector = try XCTUnwrap(CIDetector(
            ofType: CIDetectorTypeQRCode, context: CIContext(options: [.useSoftwareRenderer: true]),
            options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
        ))
        for light in [false, true] {
            for size in [CGSize(width: 320, height: 568), CGSize(width: 390, height: 844), CGSize(width: 768, height: 1024)] {
                store.saveLastSeenReleaseID("release/048")
                let model = ReleaseNotesModel(
                    catalog: catalog, currentReleaseID: "release/049", store: store, platform: .iOS
                )
                model.prepareForStartup()
                let text = try await renderedText(
                    ReleaseNotesStartupView(model: model), size: size, light: light,
                    name: "update-discord-\(Int(size.width))-\(light)", initialOnly: true
                )
                XCTAssertTrue(text.contains("Join the new Discord community"), text)
                XCTAssertTrue(text.contains("Join Discord"), text)
                let image = try XCTUnwrap(capturedImages.last)
                let urls = detector.features(in: CIImage(cgImage: image))
                    .compactMap { ($0 as? CIQRCodeFeature)?.messageString }
                XCTAssertTrue(urls.isEmpty, "The mobile invite must be a direct button, not a QR code.")
                try assertJoinButtonFill(in: image, light: light)
            }
        }
    }

    func testLibrarySourceNamesStayInlineWithAdaptiveOverflow() async throws {
        let accounts: [Account] = [
            ("plex", "Family Plex", ProviderKind.plex),
            ("jellyfin", "Cinema Server", .jellyfin),
            ("smb", "Archive NAS", .mediaShare),
            ("silo", "Weekend Silo", .silo)
        ].map { id, name, provider in
            Account(
                id: id,
                server: MediaServer(
                    id: id, name: name, baseURL: URL(string: "https://\(id).example.test")!,
                    provider: provider
                ),
                userID: id, userName: id, deviceID: "test"
            )
        }
        for (width, typeSize) in [
            (320.0, DynamicTypeSize.large), (320.0, .accessibility3),
            (390.0, .large), (768.0, .large)
        ] {
            let label = ScrollView {
                SettingsSectionGroup {
                    PlozziOSSettingsCategoryLabel(
                        category: .libraries, accounts: accounts, isAccountIncluded: { _ in true }
                    )
                }
            }
            .settingsPageSurface()
            .dynamicTypeSize(typeSize)
            let text = try await renderedText(
                label, size: CGSize(width: width, height: 844), light: false,
                name: "library-sources-\(width)-\(typeSize)", initialOnly: true
            )
            if typeSize.isAccessibilitySize {
                XCTAssertTrue(text.contains("Fam"), "Keep part of the source name, not only an ellipsis: \(text)")
                XCTAssertTrue(text.contains("+3"), text)
            } else {
                XCTAssertTrue(text.lowercased().contains("family plex"), text)
                let visibleCount = ["Family Plex", "Cinema Server", "Archive NAS"]
                    .filter { text.lowercased().contains($0.lowercased()) }.count
                XCTAssertTrue(text.contains("+\(4 - visibleCount) more"), text)
                if width == 768 { XCTAssertEqual(visibleCount, 3, text) }
            }
            XCTAssertFalse(text.contains("Weekend Silo"), text)
            try assertLibrarySourcesShareOneLine()
        }
        let label = ScrollView {
            SettingsSectionGroup {
                PlozziOSSettingsCategoryLabel(
                    category: .libraries, accounts: accounts, isAccountIncluded: { $0 == "silo" }
                )
            }
        }
        .settingsPageSurface()
        let text = try await renderedText(
            label, size: CGSize(width: 320, height: 568), light: false,
            name: "library-profile-selection", initialOnly: true
        )
        XCTAssertTrue(text.contains("Weekend Silo"), text)
        XCTAssertFalse(text.contains("Family Plex"), text)
        XCTAssertFalse(text.contains("more"), text)
        try assertLibrarySourcesShareOneLine()
    }

    private func assertLibrarySourcesShareOneLine(file: StaticString = #filePath, line: UInt = #line) throws {
        let image = try XCTUnwrap(capturedImages.last)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: image).perform([request])
        let sources = (request.results ?? []).filter {
            $0.topCandidates(1).first?.string.contains("Libraries") == false
        }
        let midpoints = sources.map { $0.boundingBox.midY * CGFloat(image.height) }
        let first = try XCTUnwrap(midpoints.first, file: file, line: line)
        for midpoint in midpoints {
            XCTAssertEqual(midpoint, first, accuracy: 5,
                           "Source names and overflow must share one line.", file: file, line: line)
        }
    }

    private func assertJoinButtonFill(in image: CGImage, light: Bool) throws {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: image).perform([request])
        let label = try XCTUnwrap(request.results?.first {
            $0.topCandidates(1).first?.string == "Join Discord"
        })
        let point = CGPoint(
            x: floor(label.boundingBox.minX * CGFloat(image.width)) - 8,
            y: floor((1 - label.boundingBox.midY) * CGFloat(image.height))
        )
        let pixel = try XCTUnwrap(image.cropping(to: CGRect(origin: point, size: CGSize(width: 1, height: 1))))
        var rgba = [UInt8](repeating: 0, count: 4)
        try rgba.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(
                data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        XCTAssertLessThanOrEqual(Int(rgba[0...2].max()!) - Int(rgba[0...2].min()!), 2, "Use Plozz's monochrome CTA, not system blue.")
        if light {
            XCTAssertLessThan(rgba[0], 52)
        } else {
            XCTAssertGreaterThan(rgba[0], 230)
        }
    }

    private func renderedText(
        _ content: some View, size: CGSize, light: Bool, name: String,
        initialOnly: Bool = false, leadingColumn: Bool = false
    ) async throws -> String {
        let deadline = ContinuousClock.now + .seconds(5)
        while !UIApplication.shared.connectedScenes.contains(where: { $0.activationState == .foregroundActive }),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = light ? .light : .dark
        window.rootViewController = UIHostingController(rootView:
            content
                .environment(\.themePalette, light ? .light : .dark)
                .environment(\.colorScheme, light ? .light : .dark)
                .environment(\.locale, Locale(identifier: "en_US"))
        )
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        let scrolls = scrollViews(in: window)
        // UIKit reports the detail collection as full-width; the narrow scroll owns the sidebar.
        let scroll = try XCTUnwrap(leadingColumn ? scrolls.first {
            $0.bounds.width > 0 && $0.bounds.width < window.bounds.width / 2
        } : scrolls.first, scrolls.map {
            "\(type(of: $0)): \($0.accessibilityIdentifier ?? "unidentified") \($0.frame)"
        }.joined(separator: "\n"))
        if initialOnly {
            XCTAssertLessThanOrEqual(scroll.contentSize.width, scroll.bounds.width + 1)
            return try recognizedText(in: window, name: name)
        }
        for _ in 0..<5 {
            scroll.setContentOffset(CGPoint(
                x: 0,
                y: max(-scroll.adjustedContentInset.top,
                       scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
            ), animated: false)
            try await Task.sleep(for: .milliseconds(80))
            window.layoutIfNeeded()
        }
        XCTAssertLessThanOrEqual(scroll.contentSize.width, scroll.bounds.width + 1)
        var text = try recognizedText(in: window, name: "\(name)-bottom")
        for index in 0..<12 {
            let top = -scroll.adjustedContentInset.top
            if scroll.contentOffset.y <= top { return text }
            scroll.setContentOffset(CGPoint(
                x: 0, y: max(top, scroll.contentOffset.y - scroll.bounds.height * 0.55)
            ), animated: false)
            try await Task.sleep(for: .milliseconds(100))
            window.layoutIfNeeded()
            text += " " + (try recognizedText(in: window, name: "\(name)-above-bottom-\(index)"))
        }
        XCTFail("The bounded capture did not reach the top of \(name).")
        return text
    }

    private func recognizedText(in window: UIWindow, name: String) throws -> String {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        let bitmap = try XCTUnwrap(image.cgImage)
        capturedImages.append(bitmap)
        try VNImageRequestHandler(cgImage: bitmap).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }

    private func scrollViews(in view: UIView) -> [UIScrollView] {
        ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap { scrollViews(in: $0) }
    }
}
#endif
