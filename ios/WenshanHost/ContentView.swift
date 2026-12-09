import SwiftUI
import UIKit
import WenshanClipboard

/// 宿主 App 根视图：三栏原生 Tab 结构（总览 / 剪贴板 / 设置）。
struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase

    @State private var selectedTab = 0
    @State private var text = ""
    @State private var dataStatus = "准备中…"
    @State private var isAppGroupConnected = false
    @State private var freqCount = 0
    @State private var userCount = 0
    @State private var phraseCount = 0
    @State private var calibratedKeyCount = 0

    private let clipboardService = IOSClipboardService.hostShared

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
                    freqCount: freqCount,
                    userCount: userCount,
                    calibratedKeyCount: calibratedKeyCount,
                    clipboardService: clipboardService,
                    onRefreshData: refreshData,
                    onClearLearning: clearLearning
                )
            }
        }
        .task {
            clipboardService.start(allowed: true)
            refreshData()
            if KeyboardSettings.autoCaptureSystemPasteboard {
                _ = await clipboardService.captureSystemPasteboardIfChanged()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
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

                Section {
                    Button(action: onOpenClipboardTab) {
                        HStack(spacing: 12) {
                            Image(systemName: "doc.on.clipboard.fill")
                                .font(.title3)
                                .foregroundStyle(.tint)
                                .frame(width: 32, height: 32)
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
                                .font(.subheadline)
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
                                    .font(.caption)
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

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 14)
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 0.17, green: 0.24, blue: 0.31), Color(red: 0.09, green: 0.14, blue: 0.20)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Image(systemName: "mountain.2.fill")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.92))
            }
            .frame(width: 56, height: 56)
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                Text("文山输入法")
                    .font(.title3.weight(.semibold))
                Text("自然码双拼 · iCloud 跨端剪贴板")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    StatusPill(
                        text: dataStatus,
                        color: isAppGroupConnected ? .green : .orange
                    )
                    StatusPill(
                        text: syncShortLabel,
                        color: syncColor
                    )
                }
            }
        }
    }

    private var syncShortLabel: String {
        switch syncStatus {
        case .synced: return "iCloud 已同步"
        case .syncing: return "同步中…"
        case .idle: return "iCloud 就绪"
        case .unavailable: return "仅本机"
        case .error: return "同步异常"
        }
    }

    private var syncColor: Color {
        switch syncStatus {
        case .synced, .idle: return .blue
        case .syncing: return .teal
        case .unavailable: return .secondary
        case .error: return .red
        }
    }
}

private struct StatusPill: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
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
                .font(.caption2.weight(.bold))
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
    let freqCount: Int
    let userCount: Int
    let calibratedKeyCount: Int
    let clipboardService: IOSClipboardService
    let onRefreshData: () -> Void
    let onClearLearning: () -> Void

    @State private var defaultMode = KeyboardSettings.defaultMode
    @State private var rememberMode = KeyboardSettings.rememberMode
    @State private var pageSize = KeyboardSettings.candidatePageSize
    @State private var accentName = KeyboardSettings.accentName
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

                    VStack(alignment: .leading, spacing: 10) {
                        Text("强调色")
                        HStack(spacing: 12) {
                            ForEach(accentOptions, id: \.id) { option in
                                Button {
                                    accentName = option.id
                                    KeyboardSettings.accentName = option.id
                                } label: {
                                    Circle()
                                        .fill(option.color)
                                        .frame(width: 26, height: 26)
                                        .overlay {
                                            if accentName == option.id {
                                                Image(systemName: "checkmark")
                                                    .font(.caption2.weight(.bold))
                                                    .foregroundStyle(.white)
                                            }
                                        }
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(option.title)
                                .accessibilityAddTraits(accentName == option.id ? .isSelected : [])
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
