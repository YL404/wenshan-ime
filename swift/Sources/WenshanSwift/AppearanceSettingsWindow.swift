import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
private final class FontCatalogStore {
    private(set) var fonts: [ChineseFontOption] = []
    private(set) var isLoading = false
    private(set) var hasLoaded = false

    @ObservationIgnored private var previewFontCache: [String: NSFont] = [:]

    func loadIfNeeded() {
        guard !hasLoaded, !isLoading else { return }
        reload()
    }

    func reload() {
        guard !isLoading else { return }
        isLoading = true
        Task { @MainActor [weak self] in
            // CoreText 全字族扫描与字形探测脱离主线程，避免打开设置窗时卡顿。
            let loaded = await Task.detached(priority: .userInitiated) {
                ChineseFontCatalog.loadAvailableChineseFonts()
            }.value
            guard let self else { return }
            self.fonts = loaded
            self.previewFontCache.removeAll()
            self.isLoading = false
            self.hasLoaded = true
        }
    }

    func previewFont(for familyName: String) -> NSFont {
        if let cached = previewFontCache[familyName] {
            return cached
        }
        let resolved = ChineseFontCatalog.resolveCandidateFonts(
            familyName: familyName,
            size: AppearanceSettings.candidateFontSize
        ).regular
        previewFontCache[familyName] = resolved
        return resolved
    }
}

/// 通过系统输入法菜单栏打开的轻量外观设置面板。
@MainActor
final class AppearanceSettingsWindowController {
    static let shared = AppearanceSettingsWindowController()

    private var panel: NSPanel?
    private var windowObservers: [NSObjectProtocol] = []
    private var keyMonitor: Any?
    private let fontStore = FontCatalogStore()

    private init() {}

    func show() {
        let panel = ensurePanel()
        fontStore.loadIfNeeded()
        panel.center()
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        AppState.shared.hideAppearancePreview()
        panel?.orderOut(nil)
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }

        let style: NSWindow.StyleMask = [.titled, .closable, .resizable]
        let created = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 488, height: 640),
            styleMask: style,
            backing: .buffered,
            defer: false
        )
        created.title = "外观设置"
        created.becomesKeyOnlyIfNeeded = false
        created.level = .floating
        created.hidesOnDeactivate = false
        created.minSize = NSSize(width: 440, height: 520)
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        created.isReleasedWhenClosed = false
        created.backgroundColor = .windowBackgroundColor

        let rootView = AppearanceSettingsView(
            settings: AppearanceSettings.shared,
            fontStore: fontStore,
            onPreviewOnDesktop: { [weak created] in
                AppState.shared.showAppearancePreview(anchorFrame: created?.frame)
            }
        )

        let effectView = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 488, height: 640))
        effectView.material = .windowBackground
        effectView.blendingMode = .behindWindow
        effectView.state = .followsWindowActiveState

        let hostingView = NSHostingView(rootView: rootView)
        hostingView.sizingOptions = []
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        effectView.addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: effectView.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: effectView.bottomAnchor),
        ])
        created.contentView = effectView

        let center = NotificationCenter.default
        windowObservers.append(center.addObserver(
            forName: NSWindow.willCloseNotification,
            object: created,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                AppState.shared.hideAppearancePreview()
            }
        })

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak created] event in
            let keyCode = event.keyCode
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let consumed = MainActor.assumeIsolated {
                guard let self, let created, created.isKeyWindow else { return false }
                if let editor = created.firstResponder as? NSTextView, editor.hasMarkedText() {
                    return false
                }
                if modifiers.isEmpty && keyCode == 53 {
                    self.close()
                    return true
                }
                return false
            }
            return consumed ? nil : event
        }

        self.panel = created
        return created
    }
}

private struct AppearanceSettingsView: View {
    let settings: AppearanceSettings
    let fontStore: FontCatalogStore
    let onPreviewOnDesktop: () -> Void

    @Environment(\.colorScheme) private var environmentColorScheme
    @State private var searchText = ""

    private var isDark: Bool {
        environmentColorScheme == .dark
    }

    private var normalizedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var showSystemFontRow: Bool {
        if normalizedQuery.isEmpty { return true }
        return "跟随系统 默认 system".localizedStandardContains(normalizedQuery)
    }

    private var filteredFonts: [ChineseFontOption] {
        guard !normalizedQuery.isEmpty else { return fontStore.fonts }
        return fontStore.fonts.filter { option in
            option.displayName.localizedStandardContains(normalizedQuery)
                || option.familyName.localizedStandardContains(normalizedQuery)
        }
    }

    private var resolvedPalette: CandidatePalette {
        resolvePalette(for: settings.colorScheme, isDark: isDark)
    }

    var body: some View {
        VStack(spacing: 0) {
            previewSection
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 12)

            Divider()

            colorSchemeSection
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

            Divider()

            fontSection
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            footerBar
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 顶部预览

    private var previewSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("候选窗预览")
                    .font(.headline)
                Spacer()
                Button {
                    onPreviewOnDesktop()
                } label: {
                    Label("桌面试看", systemImage: "macwindow")
                        .font(.subheadline)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("在窗口上方弹出真实液态玻璃候选条，直观对比当前桌面背景效果")
            }

            CandidatePreviewStage(
                palette: resolvedPalette,
                regularFont: settings.regularFont,
                selectedFont: settings.selectedFont,
                isDark: isDark
            )
        }
    }

    // MARK: - 配色组合

    private var colorSchemeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("配色组合")
                    .font(.headline)
                Spacer()
                Text(settings.colorScheme.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            let columns = [GridItem(.adaptive(minimum: 108), spacing: 8)]
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(CandidateColorScheme.allCases) { scheme in
                    ColorSchemeCard(
                        scheme: scheme,
                        palette: resolvePalette(for: scheme, isDark: isDark),
                        isSelected: settings.colorScheme == scheme,
                        isDark: isDark
                    ) {
                        settings.colorScheme = scheme
                    }
                }
            }
        }
    }

    // MARK: - 候选词字体

    private var fontSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("候选词字体")
                    .font(.headline)

                Spacer()

                if fontStore.isLoading {
                    ProgressView()
                        .controlSize(.small)
                    Text("扫描中文字体…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("共 \(fontStore.fonts.count) 款支持中文")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button {
                        fontStore.reload()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("重新扫描本机已安装的中文字体")
                    .accessibilityLabel("重新扫描字体")
                }
            }

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                TextField("搜索中文字体名称", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.subheadline)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空搜索")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(isDark ? 0.08 : 0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )

            fontListContainer
        }
    }

    private var fontListContainer: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                if showSystemFontRow {
                    FontOptionRow(
                        title: "跟随系统",
                        subtitle: "系统默认界面字体",
                        previewFont: NSFont.systemFont(
                            ofSize: AppearanceSettings.candidateFontSize,
                            weight: .regular),
                        isSelected: settings.fontFamilyName == nil
                    ) {
                        settings.fontFamilyName = nil
                    }
                }

                ForEach(filteredFonts) { option in
                    FontOptionRow(
                        title: option.displayName,
                        subtitle: option.displayName == option.familyName ? nil : option.familyName,
                        previewFont: fontStore.previewFont(for: option.familyName),
                        isSelected: settings.fontFamilyName == option.familyName
                    ) {
                        settings.fontFamilyName = option.familyName
                    }
                }

                if !fontStore.isLoading && !showSystemFontRow && filteredFonts.isEmpty {
                    Text("没有匹配的中文字体")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                }
            }
            .padding(4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(isDark ? 0.05 : 0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - 底部栏

    private var footerBar: some View {
        HStack {
            Text("\(settings.currentFontDisplayName) · \(settings.colorScheme.title)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button("恢复默认") {
                settings.resetToDefaults()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(settings.isDefault)
        }
    }
}

// MARK: - 预览画布

private struct CandidatePreviewStage: View {
    let palette: CandidatePalette
    let regularFont: NSFont
    let selectedFont: NSFont
    let isDark: Bool

    private static let sampleItems: [(index: String, text: String)] = [
        ("1", "文山"),
        ("2", "文化"),
        ("3", "文字"),
        ("4", "文章"),
        ("5", "文案"),
    ]

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: isDark
                            ? [
                                Color(red: 0.14, green: 0.16, blue: 0.21),
                                Color(red: 0.09, green: 0.10, blue: 0.13),
                            ]
                            : [
                                Color(red: 0.88, green: 0.91, blue: 0.95),
                                Color(red: 0.93, green: 0.91, blue: 0.88),
                            ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )

            HStack(spacing: 2) {
                ForEach(Self.sampleItems, id: \.index) { item in
                    let isSelected = item.index == "1"
                    HStack(spacing: 3) {
                        Text(item.index)
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(
                                Color(nsColor: isSelected ? palette.selectedLabelColor : palette.normalLabelColor)
                            )
                            .frame(width: 10, alignment: .center)

                        Text(item.text)
                            .font(Font(isSelected ? selectedFont : regularFont))
                            .foregroundStyle(
                                Color(nsColor: isSelected ? palette.selectedTextColor : palette.normalTextColor)
                            )
                    }
                    .shadow(
                        color: (isSelected ? palette.selectedTextShadow : palette.normalTextShadow)
                            ? Color.black.opacity(0.30)
                            : Color.clear,
                        radius: 1.2,
                        x: 0,
                        y: 0.5
                    )
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3.5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isSelected ? Color(nsColor: palette.selectionTintColor) : Color.clear)
                    )
                }

                Image(systemName: "chevron.right")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color(nsColor: palette.normalLabelColor))
                    .padding(.leading, 2)
            }
            .padding(6)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: palette.previewSurfaceColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(isDark ? 0.16 : 0.65), lineWidth: 0.8)
            )
            .shadow(color: Color.black.opacity(isDark ? 0.35 : 0.12), radius: 8, y: 3)
        }
        .frame(height: 76)
    }
}

// MARK: - 配色卡片

private struct ColorSchemeCard: View {
    let scheme: CandidateColorScheme
    let palette: CandidatePalette
    let isSelected: Bool
    let isDark: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    HStack(spacing: 2) {
                        Text("1")
                            .font(.system(size: 8.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(Color(nsColor: palette.selectedLabelColor))
                        Text("文")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color(nsColor: palette.selectedTextColor))
                    }
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color(nsColor: palette.selectionTintColor))
                    )

                    HStack(spacing: 2) {
                        Text("2")
                            .font(.system(size: 8.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(Color(nsColor: palette.normalLabelColor))
                        Text("山")
                            .font(.system(size: 10.5, weight: .regular))
                            .foregroundStyle(Color(nsColor: palette.normalTextColor))
                    }
                    .padding(.horizontal, 3)
                    .padding(.vertical, 2)

                    Spacer(minLength: 0)
                }
                .padding(4)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(nsColor: palette.previewSurfaceColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.primary.opacity(isDark ? 0.16 : 0.10), lineWidth: 0.6)
                )

                HStack(spacing: 4) {
                    Text(scheme.title)
                        .font(.caption)
                        .fontWeight(isSelected ? .semibold : .regular)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }
            .padding(7)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        isSelected
                            ? Color.accentColor.opacity(isDark ? 0.16 : 0.10)
                            : Color.primary.opacity(isDark ? 0.05 : 0.03)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.accentColor : Color.primary.opacity(0.08),
                        lineWidth: isSelected ? 1.5 : 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 字体列表行

private struct FontOptionRow: View {
    let title: String
    let subtitle: String?
    let previewFont: NSFont
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.subheadline)
                        .fontWeight(isSelected ? .semibold : .regular)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                Text("文山输入法")
                    .font(Font(previewFont))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Image(systemName: "checkmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .opacity(isSelected ? 1 : 0)
                    .frame(width: 14)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

@MainActor
private func resolvePalette(for scheme: CandidateColorScheme, isDark: Bool) -> CandidatePalette {
    let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
    var result: CandidatePalette?
    if let appearance {
        appearance.performAsCurrentDrawingAppearance {
            result = scheme.palette(isDark: isDark)
        }
    }
    return result ?? scheme.palette(isDark: isDark)
}
