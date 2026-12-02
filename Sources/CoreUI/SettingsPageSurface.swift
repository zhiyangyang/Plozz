#if os(iOS) && canImport(SwiftUI)
import SwiftUI
import UIKit

/// Canonical root for an iPhone/iPad settings screen. It pairs the standard
/// settings list behavior with Plozz's theme-aware page surface so new screens
/// cannot accidentally fall back to SwiftUI's system grouped colors.
public struct SettingsPageList<Content: View>: View {
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        List {
            content
        }
        .settingsPageSurface()
    }
}

/// Composite panels can contain several NavigationLinks. Hosting a whole panel
/// in one List cell lets native row activation push all of its destinations.
public struct SettingsPageScroll<Content: View>: View {
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MobileSettingsMetrics.sectionSpacing) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .settingsPageSurface()
    }
}

public struct SettingsPageSurface: ViewModifier {
    @Environment(\.themePalette) private var palette
    private let titleDisplayMode: NavigationBarItem.TitleDisplayMode
    private let horizontalInset: CGFloat
    private let contentMaxWidth: CGFloat

    public init(
        titleDisplayMode: NavigationBarItem.TitleDisplayMode = .inline,
        horizontalInset: CGFloat = MobileSettingsMetrics.pageInset,
        contentMaxWidth: CGFloat = PlozziOSPageMetrics.formMaxWidth
    ) {
        self.titleDisplayMode = titleDisplayMode
        self.horizontalInset = horizontalInset
        self.contentMaxWidth = contentMaxWidth
    }

    public func body(content: Content) -> some View {
        content
            .tint(palette.primaryText)
            .toggleStyle(SettingsSwitchToggleStyle())
            .listStyle(.plain)
            .listRowSpacing(MobileSettingsMetrics.sectionSpacing)
            .scrollContentBackground(.hidden)
            .contentMargins(.vertical, 24, for: .scrollContent)
            .settingsScrollIndicators()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaPadding(.horizontal, horizontalInset)
            // Pushed navigation hosts need their own copy of the sheet background.
            .settingsPageBackground(paintsDialogBackground: true)
            .toolbarBackground(.hidden, for: .navigationBar)
            .navigationBarTitleDisplayMode(titleDisplayMode)
            .frame(maxWidth: contentMaxWidth)
            .frame(maxWidth: .infinity)
    }
}

public extension View {
    func settingsPageSurface(
        titleDisplayMode: NavigationBarItem.TitleDisplayMode = .inline,
        horizontalInset: CGFloat = MobileSettingsMetrics.pageInset,
        contentMaxWidth: CGFloat = PlozziOSPageMetrics.formMaxWidth
    ) -> some View {
        modifier(SettingsPageSurface(
            titleDisplayMode: titleDisplayMode,
            horizontalInset: horizontalInset,
            contentMaxWidth: contentMaxWidth
        ))
    }

    /// Stops native scroll indicators above the bottom scroll-edge effect.
    ///
    /// `contentMargins` alone is not honored by every SwiftUI scroll host (the
    /// NavigationSplitView sidebar and List reset it), so the native
    /// `UIScrollView` insets are also kept in sync.
    func settingsScrollIndicators() -> some View {
        contentMargins(
            .bottom, MobileSettingsMetrics.scrollIndicatorBottomInset, for: .scrollIndicators
        )
        .background {
            SettingsScrollIndicatorInsetter(
                bottomInset: MobileSettingsMetrics.scrollIndicatorBottomInset
            )
        }
    }
}

private struct SettingsScrollIndicatorInsetter: UIViewRepresentable {
    let bottomInset: CGFloat

    func makeUIView(context: Context) -> InsetterView {
        InsetterView(bottomInset: bottomInset)
    }

    func updateUIView(_ view: InsetterView, context: Context) {
        view.bottomInset = bottomInset
        view.refreshScrollViews()
    }

    final class InsetterView: UIView {
        var bottomInset: CGFloat {
            didSet { applyToObservedScrollViews() }
        }

        private var observations: [NSKeyValueObservation] = []
        private var observedScrollViews: [ObjectIdentifier: UIScrollView] = [:]
        private var isApplying = false

        init(bottomInset: CGFloat) {
            self.bottomInset = bottomInset
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            backgroundColor = .clear
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else {
                observations.removeAll()
                observedScrollViews.removeAll()
                return
            }
            // SwiftUI has not laid out the scroll host yet when this background
            // is first inserted; attach on the next main-queue turn.
            DispatchQueue.main.async { [weak self] in
                self?.refreshScrollViews()
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            refreshScrollViews()
        }

        func refreshScrollViews() {
            for scrollView in candidateScrollViews() {
                let id = ObjectIdentifier(scrollView)
                guard observedScrollViews[id] == nil else { continue }
                observedScrollViews[id] = scrollView
                observations.append(scrollView.observe(\.contentOffset) { [weak self] _, _ in
                    self?.applyToObservedScrollViews()
                })
                observations.append(scrollView.observe(\.contentSize) { [weak self] _, _ in
                    self?.applyToObservedScrollViews()
                })
            }
            applyToObservedScrollViews()
        }

        private func applyToObservedScrollViews() {
            guard !isApplying else { return }
            isApplying = true
            for scrollView in observedScrollViews.values {
                scrollView.automaticallyAdjustsScrollIndicatorInsets = false
                var vertical = scrollView.verticalScrollIndicatorInsets
                if abs(vertical.bottom - bottomInset) > 0.5 {
                    vertical.bottom = bottomInset
                    scrollView.verticalScrollIndicatorInsets = vertical
                }
                var legacy = scrollView.scrollIndicatorInsets
                if abs(legacy.bottom - bottomInset) > 0.5 {
                    legacy.bottom = bottomInset
                    scrollView.scrollIndicatorInsets = legacy
                }
            }
            isApplying = false
        }

        /// The background can land either inside the scroll content or beside
        /// the scroll view, depending on the host. Support both arrangements.
        private func candidateScrollViews() -> [UIScrollView] {
            var ancestor: UIView? = superview
            while let view = ancestor {
                if let scrollView = view as? UIScrollView {
                    return [scrollView]
                }
                let scrollViews = descendants(of: view, excluding: self)
                if !scrollViews.isEmpty {
                    return scrollViews
                }
                ancestor = view.superview
            }
            return []
        }

        private func descendants(of root: UIView, excluding excluded: UIView) -> [UIScrollView] {
            var scrollViews: [UIScrollView] = []
            var stack = root.subviews
            while let view = stack.popLast() {
                guard view !== excluded else { continue }
                if let scrollView = view as? UIScrollView {
                    scrollViews.append(scrollView)
                } else {
                    stack.append(contentsOf: view.subviews)
                }
            }
            return scrollViews
        }
    }
}
#endif
