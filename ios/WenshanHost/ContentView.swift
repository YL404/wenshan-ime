import SwiftUI
import UIKit
import WenshanClipboard

/// 跨页统一的 iCloud 同步状态表现（图标 + 短文案 + 语义色），避免仅靠圆点颜色传达状态。
struct SyncStatusPresentation {
    let shortLabel: String
    let symbolName: String
    let color: Color

    init(_ status: ClipboardSyncStatus) {
        switch status {
        case .synced:
            shortLabel = "iCloud 已同步"
            symbolName = "checkmark.icloud.fill"
            color = .green
        case .syncing:
            shortLabel = "同步中…"
            symbolName = "arrow.triangle.2.circlepath.icloud"
            color = .accentColor
        case .idle:
            shortLabel = "iCloud 就绪"
            symbolName = "icloud"
            color = .secondary
        case .unavailable:
            shortLabel = "仅本机"
            symbolName = "icloud.slash"
            color = .orange
        case .error:
            shortLabel = "同步异常"
            symbolName = "exclamationmark.icloud.fill"
            color = .red
        }
    }
}

/// 宿主 App 根视图：三栏原生 Tab 结构（总览 / 剪贴板 / 设置）。
struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase

    @State private var selectedTab = 0
    @State private var accentName = KeyboardSettings.accentName
    @State private var text = ""
    @State private var dataStatus = "准备中…"
    @State private var isAppGroupConnected = false
    @State private var freqCount = 0
    @State private var userCount = 0
    @State private var phraseCount = 0
    @State private var calibratedKeyCount = 0

    private let clipboardService = IOSClipboardService.hostShared

    private var appTintColor: Color {
        Color(KeyboardSettings.namedAccent(accentName))
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("总览", systemImage: "keyboard", value: 0) {
                OverviewTabView(
                    testText: $text,
                    dataStatus: dataStatus,
                    isAppGroupConnected: isAppGroupConnected,
                    freqCount: freqCount,
                    userCount: userCount,
                    phraseCount: phraseCount,
                    calibratedKeyCount: calibratedKeyCount,
                    clipboardService: clipboardService,
                    onOpenClipboardTab: { selectedTab = 1 },
                    onRefreshData: refreshData
                )
            }

            Tab("剪贴板", systemImage: "doc.on.clipboard", value: 1) {
                NavigationStack {
                    ClipboardHostView(service: clipboardService)
                }
            }

            Tab("设置", systemImage: "gearshape", value: 2) {
                SettingsTabView(
                    accentName: $accentName,
                    freqCount: freqCount,
                    userCount: userCount,
                    calibratedKeyCount: calibratedKeyCount,
                    clipboardService: clipboardService,
                    onRefreshData: refreshData,
                    onClearLearning: clearLearning
                )
            }
        }
        .tint(appTintColor)
        .task {
            clipboardService.start(allowed: true)
            refreshData()
            if KeyboardSettings.autoCaptureSystemPasteboard {
                _ = await clipboardService.captureSystemPasteboardIfChanged()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                accentName = KeyboardSettings.accentName
                refreshData()
                clipboardService.refreshOnAppear(syncRemote: true)
                if KeyboardSettings.autoCaptureSystemPasteboard {
                    Task {
                        _ = await clipboardService.captureSystemPasteboardIfChanged()
                    }
                }
            }
        }
    }

    private func refreshData() {
        guard let directory = AppGroup.dataDirectoryURL else {
            dataStatus = "未连接 App Group"
            isAppGroupConnected = false
            freqCount = 0
            userCount = 0
            phraseCount = 0
            calibratedKeyCount = 0
            return
        }
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        dataStatus = "App Group 已连接"
        isAppGroupConnected = true
        freqCount = lineCount(directory.appendingPathComponent("freq.tsv"))
        userCount = lineCount(directory.appendingPathComponent("userdict.tsv"))
        phraseCount = lineCount(directory.appendingPathComponent("phrases.tsv"))
        calibratedKeyCount = calibratedCount(directory.appendingPathComponent("touch_calibration.json"))
    }

    private func calibratedCount(_ url: URL) -> Int {
        struct Entry: Decodable { let count: Int }
        struct Snapshot: Decodable { let perKey: [String: Entry] }
        guard let data = try? Data(contentsOf: url),
              let snap = try? JSONDecoder().decode(Snapshot.self, from: data)
        else { return 0 }
        return snap.perKey.values.filter { $0.count >= 4 }.count
    }

    private func lineCount(_ url: URL) -> Int {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return 0 }
        return text.split(separator: "\n").filter { !$0.isEmpty && !$0.hasPrefix("#") }.count
    }

    private func clearLearning() {
        guard let directory = AppGroup.dataDirectoryURL else { return }
        let fm = FileManager.default
        try? fm.removeItem(at: directory.appendingPathComponent("freq.tsv"))
        try? fm.removeItem(at: directory.appendingPathComponent("userdict.tsv"))
        try? fm.removeItem(at: directory.appendingPathComponent("touch_calibration.json"))
        refreshData()
    }
}

// MARK: - 总览页

private struct OverviewTabView: View {
    @Environment(\.openURL) private var openURL

    @Binding var testText: String
    let dataStatus: String
    let isAppGroupConnected: Bool
    let freqCount: Int
    let userCount: Int
    let phraseCount: Int
    let calibratedKeyCount: Int
    let clipboardService: IOSClipboardService
    let onOpenClipboardTab: () -> Void
    let onRefreshData: () -> Void

    @State private var showGuide = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HeroHeaderCard(
                        isAppGroupConnected: isAppGroupConnected,
                        dataStatus: dataStatus,
                        syncStatus: clipboardService.syncStatus
                    )
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                }

                if !isAppGroupConnected {
                    Section {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("需要完成键盘设置", systemImage: "exclamationmark.triangle.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.orange)
                            Text("在系统设置中添加「文山」并开启「允许完全访问」后，共享词频与 iCloud 跨端剪贴板即可生效。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Button("打开系统设置", systemImage: "gear") {
                                openSystemSettings()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section {
                    Button(action: onOpenClipboardTab) {
                        HStack(spacing: 12) {
                            Image(systemName: "doc.on.clipboard.fill")
                                .font(.title3)
                                .foregroundStyle(.tint)
                                .frame(width: 34, height: 34)
                                .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))

                            VStack(alignment: .leading, spacing: 2) {
                                Text("跨端剪贴板")
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                if let latest = clipboardService.items.first {
                                    Text(latest.previewText)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                } else {
                                    Text(clipboardService.syncStatus.label)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }

                            Spacer()

                            Text("\(clipboardService.items.count) 条")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                } header: {
                    Text("最近同步")
                }

                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("点这里切到文山键盘试打或呼出剪贴板…", text: $testText, axis: .vertical)
                            .lineLimit(3...6)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.asciiCapable)
                        if !testText.isEmpty {
                            HStack {
                                Spacer()
                                Button("清空") { testText = "" }
                                    .font(.caption)
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                } header: {
                    Text("快速试打")
                }

                Section {
                    HStack(spacing: 0) {
                        MetricTile(title: "用户词频", value: "\(freqCount)")
                        Divider().frame(height: 28)
                        MetricTile(title: "自造词", value: "\(userCount)")
                        Divider().frame(height: 28)
                        MetricTile(title: "自定义短语", value: "\(phraseCount)")
                    }
                    .padding(.vertical, 4)

                    if calibratedKeyCount > 0 {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("盲打热区校准")
                                    .font(.subheadline)
                                Spacer()
                                Text("\(calibratedKeyCount) / 26 键")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            ProgressView(value: Double(calibratedKeyCount), total: 26)
                                .tint(.accentColor)
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    HStack {
                        Text("词库与学习")
                        Spacer()
                        Button("刷新", action: onRefreshData)
                            .font(.caption)
                            .textCase(nil)
                    }
                }

                Section {
                    DisclosureGroup("启用键盘与完全访问指引", isExpanded: $showGuide) {
                        VStack(alignment: .leading, spacing: 10) {
                            GuideStepRow(number: "1", text: "打开系统「设置 → 通用 → 键盘 → 键盘 → 添加新键盘 → 文山」。")
                            GuideStepRow(number: "2", text: "点进刚添加的「文山」，开启「允许完全访问」以启用共享数据与 iCloud 跨端剪贴板。")
                            GuideStepRow(number: "3", text: "在任意输入框长按地球键切换到文山；空闲顶栏右侧点击剪贴板图标即可展开历史。")

                            Button("前往系统设置", systemImage: "arrow.up.forward.app") {
                                openSystemSettings()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .padding(.top, 2)
                        }
                        .padding(.vertical, 6)
                    }

                    LabeledContent("版本", value: Self.appVersionText)
                }
            }
            .navigationTitle("文山")
            .refreshable {
                onRefreshData()
                await clipboardService.syncNow()
            }
        }
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        openURL(url)
    }

    private static var appVersionText: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "-"
        let build = info?["CFBundleVersion"] as? String ?? "-"
        return "\(short) (\(build))"
    }
}

private struct HeroHeaderCard: View {
    let isAppGroupConnected: Bool
    let dataStatus: String
    let syncStatus: ClipboardSyncStatus

    private var syncPresentation: SyncStatusPresentation {
        SyncStatusPresentation(syncStatus)
    }

    var body: some View {
        HStack(spacing: 14) {
            appIconView
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(.primary.opacity(0.10), lineWidth: 0.5)
                }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                Text("文山输入法")
                    .font(.title3.weight(.semibold))
                Text("自然码双拼与跨端剪贴板")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        statusBadges
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        statusBadges
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var statusBadges: some View {
        StatusPill(
            text: dataStatus,
            symbolName: isAppGroupConnected ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
            color: isAppGroupConnected ? .green : .orange
        )
        StatusPill(
            text: syncPresentation.shortLabel,
            symbolName: syncPresentation.symbolName,
            color: syncPresentation.color
        )
    }

    @ViewBuilder
    private var appIconView: some View {
        if let icon = Bundle.main.appIconImage {
            Image(uiImage: icon)
                .resizable()
                .scaledToFill()
        } else {
            ZStack {
                Rectangle().fill(Color.accentColor.gradient)
                Image(systemName: "mountain.2.fill")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white)
            }
        }
    }
}

private extension Bundle {
    var appIconImage: UIImage? {
        guard let icons = infoDictionary?["CFBundleIcons"] as? [String: Any],
              let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
              let files = primary["CFBundleIconFiles"] as? [String],
              let name = files.last
        else { return nil }
        return UIImage(named: name)
    }
}

private struct StatusPill: View {
    let text: String
    let symbolName: String
    let color: Color

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbolName)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(color)
            Text(text)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(color.opacity(0.12), in: Capsule())
    }
}

private struct MetricTile: View {
    let title: String
    let value: String

    var body: some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct GuideStepRow: View {
    let number: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(number)
                .font(.caption2.weight(.bold).monospacedDigit())
                .foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(Color.accentColor, in: Circle())
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - 设置页

private struct SettingsTabView: View {
    @Binding var accentName: String
    let freqCount: Int
    let userCount: Int
    let calibratedKeyCount: Int
    let clipboardService: IOSClipboardService
    let onRefreshData: () -> Void
    let onClearLearning: () -> Void

    @State private var defaultMode = KeyboardSettings.defaultMode
    @State private var rememberMode = KeyboardSettings.rememberMode
    @State private var pageSize = KeyboardSettings.candidatePageSize
    @State private var dynamicFont = KeyboardSettings.dynamicCandidateFont
    @State private var spaceReverts = KeyboardSettings.spaceRevertsPunctuation
    @State private var hapticStrength = KeyboardSettings.hapticStrength
    @State private var autoCapturePasteboard = KeyboardSettings.autoCaptureSystemPasteboard
    @State private var diagnosticLog = KeyboardSettings.diagnosticLog
    @State private var showClearLearningConfirm = false

    private let accentOptions: [(id: String, title: String, color: Color)] = [
        ("blue", "海蓝", .blue),
        ("orange", "暖橙", .orange),
        ("pink", "樱粉", .pink),
        ("purple", "绛紫", .purple),
        ("green", "翠绿", .green),
        ("teal", "青碧", .teal),
        ("red", "朱红", .red),
    ]

    private let accentGridColumns = [GridItem(.adaptive(minimum: 44), spacing: 6)]

    private var selectedAccentColor: Color {
        accentOptions.first(where: { $0.id == accentName })?.color ?? .blue
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("默认中英文", selection: $defaultMode) {
                        Text("中文").tag("chinese")
                        Text("English").tag("english")
                    }
                    .onChange(of: defaultMode) { _, value in
                        KeyboardSettings.defaultMode = value
                    }

                    Toggle("沿用上次的中英文", isOn: $rememberMode)
                        .onChange(of: rememberMode) { _, value in
                            KeyboardSettings.rememberMode = value
                            if !value { KeyboardSettings.lastMode = nil }
                        }

                    Stepper("每页候选数：\(pageSize)", value: $pageSize, in: 1...9)
                        .onChange(of: pageSize) { _, value in
                            KeyboardSettings.candidatePageSize = value
                        }

                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("强调色")
                            Spacer()
                            Text(accentOptions.first(where: { $0.id == accentName })?.title ?? "海蓝")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }

                        CandidateBarPreview(
                            accentColor: selectedAccentColor,
                            followsDynamicType: dynamicFont
                        )

                        LazyVGrid(columns: accentGridColumns, spacing: 6) {
                            ForEach(accentOptions, id: \.id) { option in
                                let selected = accentName == option.id
                                Button {
                                    accentName = option.id
                                    KeyboardSettings.accentName = option.id
                                } label: {
                                    ZStack {
                                        Circle()
                                            .fill(option.color)
                                            .frame(width: 28, height: 28)
                                        if selected {
                                            Circle()
                                                .strokeBorder(option.color, lineWidth: 2)
                                                .frame(width: 36, height: 36)
                                            Image(systemName: "checkmark")
                                                .font(.caption2.weight(.bold))
                                                .foregroundStyle(.white)
                                        }
                                    }
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Circle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(option.title)
                                .accessibilityAddTraits(selected ? .isSelected : [])
                            }
                        }
                    }
                    .padding(.vertical, 4)

                    Toggle("候选字号跟随系统文字大小", isOn: $dynamicFont)
                        .onChange(of: dynamicFont) { _, value in
                            KeyboardSettings.dynamicCandidateFont = value
                        }

                    Toggle("中文标点后按空格改回半角", isOn: $spaceReverts)
                        .onChange(of: spaceReverts) { _, value in
                            KeyboardSettings.spaceRevertsPunctuation = value
                        }

                    Picker("按键触感", selection: $hapticStrength) {
                        Text("跟随系统").tag("system")
                        Text("轻").tag("light")
                        Text("中").tag("medium")
                        Text("强").tag("heavy")
                    }
                    .onChange(of: hapticStrength) { _, value in
                        KeyboardSettings.hapticStrength = value
                    }
                } header: {
                    Text("键盘行为")
                } footer: {
                    Text("改动在键盘下次出现时生效；候选字号按系统文字大小缩放，键帽大小不变。")
                }

                Section {
                    Toggle("自动采集本机复制的内容", isOn: $autoCapturePasteboard)
                        .onChange(of: autoCapturePasteboard) { _, value in
                            KeyboardSettings.autoCaptureSystemPasteboard = value
                        }

                    Button("立即同步 iCloud 剪贴板") {
                        Task { await clipboardService.syncNow() }
                    }
                } header: {
                    Text("跨端剪贴板")
                } footer: {
                    Text("开启后，在 iPhone 复制文字或图片并在弹出键盘/回到 App 时自动记入并同步到 Mac。可在系统「设置 → App → 文山输入法 → 从其他 App 粘贴」设为「允许」以免除每次询问。")
                }

                Section {
                    Button("清空本机学习记录", role: .destructive) {
                        showClearLearningConfirm = true
                    }
                    .disabled(freqCount == 0 && userCount == 0 && calibratedKeyCount == 0)

                    Toggle("记录键盘与同步诊断日志", isOn: $diagnosticLog)
                        .onChange(of: diagnosticLog) { _, value in
                            KeyboardSettings.diagnosticLog = value
                        }

                    NavigationLink("查看诊断日志") {
                        DiagnosticLogView()
                    }
                } header: {
                    Text("数据与诊断")
                } footer: {
                    Text("词频和自造词仅保存在本机，不会上传；清空后重新打开键盘生效，短语文件 phrases.tsv 不会被清空。")
                }
            }
            .navigationTitle("设置")
            .confirmationDialog("清空本机学习记录？", isPresented: $showClearLearningConfirm) {
                Button("清空", role: .destructive) {
                    onClearLearning()
                    onRefreshData()
                }
            } message: {
                Text("会删除词频、自造词和盲打热区校准，不影响词表与短语。")
            }
        }
    }
}

/// 实时候选条预览：选完强调色或字号缩放开关立即看到键盘候选条效果。
private struct CandidateBarPreview: View {
    let accentColor: Color
    let followsDynamicType: Bool

    private var candidateFont: Font {
        followsDynamicType ? .body : .system(size: 18)
    }

    var body: some View {
        HStack(spacing: 10) {
            Text("文山")
                .font(candidateFont.weight(.semibold))
                .foregroundStyle(accentColor)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            Text("双拼")
                .font(candidateFont)
                .foregroundStyle(.primary)

            Divider().frame(height: 16)

            Text("输入法")
                .font(candidateFont)
                .foregroundStyle(.primary)

            Spacer()

            Image(systemName: "square.grid.2x2")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("候选条预览")
    }
}

private struct DiagnosticLogView: View {
    @State private var logText = KeyboardDiagnostic.read()
    @State private var copied = false

    var body: some View {
        ScrollView {
            Text(logText)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle("诊断日志")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    UIPasteboard.general.string = logText
                    copied = true
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                }
                .accessibilityLabel("复制日志")

                Button {
                    logText = KeyboardDiagnostic.read()
                    copied = false
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("刷新日志")

                Button(role: .destructive) {
                    KeyboardDiagnostic.clear()
                    logText = KeyboardDiagnostic.read()
                    copied = false
                } label: {
                    Image(systemName: "trash")
                }
                .accessibilityLabel("清空日志")
            }
        }
    }
}
