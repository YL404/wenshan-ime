import AppKit
import CoreText
import Foundation
import Observation

/// 候选窗配色组合：每套预设同时定义浅色与深色两套液态玻璃与文字参数。
enum CandidateColorScheme: String, CaseIterable, Identifiable, Sendable {
    case system
    case cinnabar
    case indigo
    case bamboo
    case amber
    case monochrome
    case wisteria
    case sakura

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .cinnabar: return "朱砂宣纸"
        case .indigo: return "松烟靛青"
        case .bamboo: return "竹青松石"
        case .amber: return "琥珀暖茶"
        case .monochrome: return "黑白极简"
        case .wisteria: return "暮霞紫藤"
        case .sakura: return "落樱海棠"
        }
    }

    var subtitle: String {
        switch self {
        case .system: return "系统液态玻璃与强调色"
        case .cinnabar: return "暖纸墨字配朱砂高亮"
        case .indigo: return "冷灰玻璃配靛青高亮"
        case .bamboo: return "淡青玻璃配松石高亮"
        case .amber: return "暖茶玻璃配琥珀高亮"
        case .monochrome: return "通透玻璃配黑白反色"
        case .wisteria: return "柔白玻璃配紫藤高亮"
        case .sakura: return "淡樱玻璃配海棠高亮"
        }
    }

    /// 必须在目标 NSAppearance 的绘制上下文中调用，确保系统动态色正确解析。
    @MainActor
    func palette(isDark: Bool) -> CandidatePalette {
        switch self {
        case .system:
            if isDark {
                return CandidatePalette(
                    panelGlassStyle: .clear,
                    panelTintColor: NSColor.black.withAlphaComponent(0.36),
                    normalTextColor: NSColor.white.withAlphaComponent(0.95),
                    normalLabelColor: NSColor.white.withAlphaComponent(0.72),
                    normalTextShadow: true,
                    selectionTintColor: NSColor.selectedContentBackgroundColor.withAlphaComponent(0.84),
                    selectedTextColor: NSColor.alternateSelectedControlTextColor,
                    selectedLabelColor: NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.86),
                    selectedTextShadow: true,
                    previewSurfaceColor: NSColor(srgbRed: 0.14, green: 0.14, blue: 0.16, alpha: 0.86)
                )
            } else {
                return CandidatePalette(
                    panelGlassStyle: .regular,
                    panelTintColor: nil,
                    normalTextColor: NSColor.labelColor,
                    normalLabelColor: NSColor.secondaryLabelColor,
                    normalTextShadow: false,
                    selectionTintColor: NSColor.selectedContentBackgroundColor.withAlphaComponent(0.92),
                    selectedTextColor: NSColor.alternateSelectedControlTextColor,
                    selectedLabelColor: NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.86),
                    selectedTextShadow: true,
                    previewSurfaceColor: NSColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 0.86)
                )
            }

        case .cinnabar:
            if isDark {
                return CandidatePalette(
                    panelGlassStyle: .clear,
                    panelTintColor: srgb(0.11, 0.10, 0.09, 0.52),
                    normalTextColor: srgb(0.96, 0.93, 0.88, 0.96),
                    normalLabelColor: srgb(0.78, 0.73, 0.67, 0.78),
                    normalTextShadow: true,
                    selectionTintColor: srgb(0.78, 0.27, 0.21, 0.88),
                    selectedTextColor: srgb(1.0, 0.99, 0.98, 0.98),
                    selectedLabelColor: srgb(1.0, 0.96, 0.94, 0.84),
                    selectedTextShadow: true,
                    previewSurfaceColor: srgb(0.16, 0.14, 0.13, 0.92)
                )
            } else {
                return CandidatePalette(
                    panelGlassStyle: .clear,
                    panelTintColor: srgb(0.97, 0.94, 0.89, 0.64),
                    normalTextColor: srgb(0.14, 0.12, 0.10, 0.96),
                    normalLabelColor: srgb(0.42, 0.37, 0.32, 0.84),
                    normalTextShadow: false,
                    selectionTintColor: srgb(0.76, 0.24, 0.18, 0.94),
                    selectedTextColor: srgb(1.0, 0.99, 0.98, 0.98),
                    selectedLabelColor: srgb(1.0, 0.95, 0.93, 0.86),
                    selectedTextShadow: true,
                    previewSurfaceColor: srgb(0.97, 0.94, 0.89, 0.94)
                )
            }

        case .indigo:
            if isDark {
                return CandidatePalette(
                    panelGlassStyle: .clear,
                    panelTintColor: srgb(0.08, 0.11, 0.17, 0.52),
                    normalTextColor: srgb(0.92, 0.95, 0.99, 0.96),
                    normalLabelColor: srgb(0.68, 0.76, 0.86, 0.78),
                    normalTextShadow: true,
                    selectionTintColor: srgb(0.24, 0.46, 0.76, 0.88),
                    selectedTextColor: srgb(0.98, 0.99, 1.0, 0.98),
                    selectedLabelColor: srgb(0.90, 0.95, 1.0, 0.84),
                    selectedTextShadow: true,
                    previewSurfaceColor: srgb(0.11, 0.15, 0.22, 0.92)
                )
            } else {
                return CandidatePalette(
                    panelGlassStyle: .clear,
                    panelTintColor: srgb(0.93, 0.95, 0.98, 0.64),
                    normalTextColor: srgb(0.11, 0.15, 0.22, 0.96),
                    normalLabelColor: srgb(0.35, 0.42, 0.52, 0.84),
                    normalTextShadow: false,
                    selectionTintColor: srgb(0.19, 0.35, 0.58, 0.94),
                    selectedTextColor: srgb(0.98, 0.99, 1.0, 0.98),
                    selectedLabelColor: srgb(0.90, 0.94, 1.0, 0.86),
                    selectedTextShadow: true,
                    previewSurfaceColor: srgb(0.93, 0.95, 0.98, 0.94)
                )
            }

        case .bamboo:
            if isDark {
                return CandidatePalette(
                    panelGlassStyle: .clear,
                    panelTintColor: srgb(0.07, 0.13, 0.11, 0.52),
                    normalTextColor: srgb(0.92, 0.97, 0.94, 0.96),
                    normalLabelColor: srgb(0.68, 0.81, 0.75, 0.78),
                    normalTextShadow: true,
                    selectionTintColor: srgb(0.17, 0.56, 0.44, 0.88),
                    selectedTextColor: srgb(0.98, 1.0, 0.99, 0.98),
                    selectedLabelColor: srgb(0.90, 0.98, 0.95, 0.84),
                    selectedTextShadow: true,
                    previewSurfaceColor: srgb(0.10, 0.17, 0.14, 0.92)
                )
            } else {
                return CandidatePalette(
                    panelGlassStyle: .clear,
                    panelTintColor: srgb(0.92, 0.96, 0.94, 0.64),
                    normalTextColor: srgb(0.10, 0.19, 0.15, 0.96),
                    normalLabelColor: srgb(0.33, 0.46, 0.40, 0.84),
                    normalTextShadow: false,
                    selectionTintColor: srgb(0.14, 0.47, 0.36, 0.94),
                    selectedTextColor: srgb(0.98, 1.0, 0.99, 0.98),
                    selectedLabelColor: srgb(0.90, 0.98, 0.95, 0.86),
                    selectedTextShadow: true,
                    previewSurfaceColor: srgb(0.92, 0.96, 0.94, 0.94)
                )
            }

        case .amber:
            if isDark {
                return CandidatePalette(
                    panelGlassStyle: .clear,
                    panelTintColor: srgb(0.13, 0.10, 0.07, 0.54),
                    normalTextColor: srgb(0.97, 0.93, 0.86, 0.96),
                    normalLabelColor: srgb(0.82, 0.73, 0.62, 0.78),
                    normalTextShadow: true,
                    selectionTintColor: srgb(0.86, 0.58, 0.19, 0.92),
                    selectedTextColor: srgb(0.12, 0.08, 0.03, 0.96),
                    selectedLabelColor: srgb(0.24, 0.16, 0.06, 0.82),
                    selectedTextShadow: false,
                    previewSurfaceColor: srgb(0.18, 0.14, 0.10, 0.92)
                )
            } else {
                return CandidatePalette(
                    panelGlassStyle: .clear,
                    panelTintColor: srgb(0.98, 0.95, 0.90, 0.64),
                    normalTextColor: srgb(0.20, 0.14, 0.09, 0.96),
                    normalLabelColor: srgb(0.49, 0.39, 0.29, 0.84),
                    normalTextShadow: false,
                    selectionTintColor: srgb(0.75, 0.41, 0.12, 0.94),
                    selectedTextColor: srgb(1.0, 0.99, 0.97, 0.98),
                    selectedLabelColor: srgb(1.0, 0.95, 0.89, 0.86),
                    selectedTextShadow: true,
                    previewSurfaceColor: srgb(0.98, 0.95, 0.90, 0.94)
                )
            }

        case .monochrome:
            if isDark {
                return CandidatePalette(
                    panelGlassStyle: .clear,
                    panelTintColor: srgb(0.08, 0.08, 0.09, 0.50),
                    normalTextColor: srgb(0.97, 0.97, 0.98, 0.96),
                    normalLabelColor: srgb(0.74, 0.74, 0.78, 0.78),
                    normalTextShadow: true,
                    selectionTintColor: srgb(0.95, 0.95, 0.97, 0.94),
                    selectedTextColor: srgb(0.08, 0.08, 0.09, 0.96),
                    selectedLabelColor: srgb(0.28, 0.28, 0.32, 0.84),
                    selectedTextShadow: false,
                    previewSurfaceColor: srgb(0.13, 0.13, 0.15, 0.92)
                )
            } else {
                return CandidatePalette(
                    panelGlassStyle: .regular,
                    panelTintColor: nil,
                    normalTextColor: srgb(0.08, 0.08, 0.09, 0.96),
                    normalLabelColor: srgb(0.38, 0.38, 0.42, 0.84),
                    normalTextShadow: false,
                    selectionTintColor: srgb(0.10, 0.10, 0.12, 0.92),
                    selectedTextColor: srgb(0.99, 0.99, 1.0, 0.98),
                    selectedLabelColor: srgb(0.86, 0.86, 0.90, 0.84),
                    selectedTextShadow: false,
                    previewSurfaceColor: srgb(0.96, 0.96, 0.97, 0.94)
                )
            }

        case .wisteria:
            if isDark {
                return CandidatePalette(
                    panelGlassStyle: .clear,
                    panelTintColor: srgb(0.11, 0.09, 0.16, 0.52),
                    normalTextColor: srgb(0.95, 0.93, 0.99, 0.96),
                    normalLabelColor: srgb(0.77, 0.72, 0.86, 0.78),
                    normalTextShadow: true,
                    selectionTintColor: srgb(0.56, 0.38, 0.82, 0.88),
                    selectedTextColor: srgb(0.99, 0.98, 1.0, 0.98),
                    selectedLabelColor: srgb(0.93, 0.90, 1.0, 0.84),
                    selectedTextShadow: true,
                    previewSurfaceColor: srgb(0.15, 0.12, 0.21, 0.92)
                )
            } else {
                return CandidatePalette(
                    panelGlassStyle: .clear,
                    panelTintColor: srgb(0.96, 0.94, 0.98, 0.64),
                    normalTextColor: srgb(0.17, 0.12, 0.24, 0.96),
                    normalLabelColor: srgb(0.45, 0.38, 0.55, 0.84),
                    normalTextShadow: false,
                    selectionTintColor: srgb(0.47, 0.30, 0.72, 0.94),
                    selectedTextColor: srgb(0.99, 0.98, 1.0, 0.98),
                    selectedLabelColor: srgb(0.94, 0.90, 1.0, 0.86),
                    selectedTextShadow: true,
                    previewSurfaceColor: srgb(0.96, 0.94, 0.98, 0.94)
                )
            }

        case .sakura:
            if isDark {
                return CandidatePalette(
                    panelGlassStyle: .clear,
                    panelTintColor: srgb(0.14, 0.09, 0.12, 0.52),
                    normalTextColor: srgb(0.98, 0.93, 0.95, 0.96),
                    normalLabelColor: srgb(0.84, 0.72, 0.77, 0.78),
                    normalTextShadow: true,
                    selectionTintColor: srgb(0.80, 0.31, 0.49, 0.90),
                    selectedTextColor: srgb(1.0, 0.98, 0.99, 0.98),
                    selectedLabelColor: srgb(1.0, 0.92, 0.95, 0.84),
                    selectedTextShadow: true,
                    previewSurfaceColor: srgb(0.19, 0.13, 0.16, 0.92)
                )
            } else {
                return CandidatePalette(
                    panelGlassStyle: .clear,
                    panelTintColor: srgb(0.98, 0.94, 0.95, 0.64),
                    normalTextColor: srgb(0.22, 0.12, 0.16, 0.96),
                    normalLabelColor: srgb(0.52, 0.37, 0.43, 0.84),
                    normalTextShadow: false,
                    selectionTintColor: srgb(0.76, 0.25, 0.44, 0.94),
                    selectedTextColor: srgb(1.0, 0.98, 0.99, 0.98),
                    selectedLabelColor: srgb(1.0, 0.92, 0.95, 0.86),
                    selectedTextShadow: true,
                    previewSurfaceColor: srgb(0.98, 0.94, 0.95, 0.94)
                )
            }
        }
    }

    private func srgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat) -> NSColor {
        NSColor(srgbRed: r, green: g, blue: b, alpha: a)
    }
}

/// 供候选窗与设置预览共用的解析后调色板。
struct CandidatePalette {
    let panelGlassStyle: NSGlassEffectView.Style
    let panelTintColor: NSColor?
    let normalTextColor: NSColor
    let normalLabelColor: NSColor
    let normalTextShadow: Bool
    let selectionTintColor: NSColor
    let selectedTextColor: NSColor
    let selectedLabelColor: NSColor
    let selectedTextShadow: Bool
    /// 供设置窗口卡片与实时预览条使用的柔和基底色。
    let previewSurfaceColor: NSColor
}

/// 经 CoreText 字形表验证支持常用简体中文的设备字族，并附带后台预渲染的 2x 模板预览图，
/// 避免列表滚动时在主线程同步加载字体与光栅化字形导致掉帧。
struct ChineseFontOption: Identifiable, Hashable, Sendable {
    let familyName: String
    let displayName: String
    let previewImage: CGImage?

    var id: String { familyName }

    static func == (lhs: ChineseFontOption, rhs: ChineseFontOption) -> Bool {
        lhs.familyName == rhs.familyName && lhs.displayName == rhs.displayName
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(familyName)
        hasher.combine(displayName)
    }
}

/// 枚举并过滤本机支持中文的字族，以及解析指定字族的常规/选中字重。
enum ChineseFontCatalog {
    static let previewSampleText = "文山输入法"
    static let previewScale: CGFloat = 2.0

    /// 覆盖高频常用且互不重复的简体汉字（含简体特有字以过滤缺简体字的纯日/韩文字体）。
    /// 直接查询字族自身 cmap（不走系统回退），避免误杀元数据不完整的开源中文字体。
    private static let probeUTF16: [UniChar] = Array("文山输入法中一是不了人在有国电".utf16)

    private static let excludedFamilies: Set<String> = [
        "LastResort",
        "Apple Color Emoji",
        "Apple Symbols",
        "Symbol",
        "Zapf Dingbats",
        "Webdings",
        "Wingdings",
        "Wingdings 2",
        "Wingdings 3",
    ]

    /// 线程安全扫描本机可用字族并离屏预渲染预览图，可在后台线程顺序执行。
    nonisolated static func loadAvailableChineseFonts() -> [ChineseFontOption] {
        guard let rawNames = CTFontManagerCopyAvailableFontFamilyNames() as? [String] else {
            return []
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let blackColor = CGColor(colorSpace: colorSpace, components: [0, 0, 0, 1])

        var seen = Set<String>()
        var options: [ChineseFontOption] = []
        options.reserveCapacity(64)

        for family in rawNames {
            guard !family.isEmpty,
                  !family.hasPrefix("."),
                  !excludedFamilies.contains(family),
                  seen.insert(family).inserted
            else { continue }

            guard let font = directFamilyFont(familyName: family, size: 14),
                  supportsChineseGlyphs(font)
            else { continue }

            let displayName =
                (CTFontCopyLocalizedName(font, kCTFontFamilyNameKey, nil) as String?)
                ?? family
            let previewImage = renderPreviewImage(
                for: font,
                colorSpace: colorSpace,
                blackColor: blackColor
            )
            options.append(
                ChineseFontOption(
                    familyName: family,
                    displayName: displayName,
                    previewImage: previewImage
                )
            )
        }

        options.sort { lhs, rhs in
            let order = lhs.displayName.localizedStandardCompare(rhs.displayName)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.familyName.localizedStandardCompare(rhs.familyName) == .orderedAscending
        }
        return options
    }

    /// 为系统默认候选字体生成与列表项同规格的 2x 模板预览图。
    nonisolated static func renderSystemPreviewImage(size: CGFloat) -> CGImage? {
        let font = CTFontCreateUIFontForLanguage(.system, size, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let blackColor = CGColor(colorSpace: colorSpace, components: [0, 0, 0, 1])
        return renderPreviewImage(for: font, colorSpace: colorSpace, blackColor: blackColor)
    }

    nonisolated private static func renderPreviewImage(
        for font: CTFont,
        colorSpace: CGColorSpace,
        blackColor: CGColor?
    ) -> CGImage? {
        guard let blackColor else { return nil }
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: blackColor,
        ]
        guard let attributed = CFAttributedStringCreate(
            kCFAllocatorDefault,
            previewSampleText as CFString,
            attrs as CFDictionary
        ) else { return nil }

        let line = CTLineCreateWithAttributedString(attributed)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let rawWidth = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        guard rawWidth.isFinite, ascent.isFinite, descent.isFinite, rawWidth > 0 else {
            return nil
        }

        let logicalWidth = ceil(rawWidth) + 2
        let logicalHeight = ceil(ascent + descent) + 4
        let pixelWidth = max(1, Int(ceil(logicalWidth * previewScale)))
        let pixelHeight = max(1, Int(ceil(logicalHeight * previewScale)))
        let bitmapInfo =
            CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        guard let ctx = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: pixelWidth * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }

        ctx.scaleBy(x: previewScale, y: previewScale)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldSmoothFonts(false)
        ctx.textPosition = CGPoint(x: 1, y: ceil(descent) + 2)
        CTLineDraw(line, ctx)
        return ctx.makeImage()
    }

    /// 仅按字族名直接构造 CTFont，并校验返回字体确实属于该字族（避免回退到默认字体）。
    nonisolated private static func directFamilyFont(familyName: String, size: CGFloat) -> CTFont? {
        let attributes: [CFString: Any] = [kCTFontFamilyNameAttribute: familyName]
        let descriptor = CTFontDescriptorCreateWithAttributes(attributes as CFDictionary)
        let font = CTFontCreateWithFontDescriptor(descriptor, size, nil)
        let resolvedFamily = CTFontCopyFamilyName(font) as String
        guard resolvedFamily == familyName else { return nil }
        return font
    }

    /// 仅查当前 CTFont 自身 cmap 表：所有探针汉字均有非零且互不相同的字形 ID。
    nonisolated private static func supportsChineseGlyphs(_ font: CTFont) -> Bool {
        var chars = probeUTF16
        var glyphs = Array<CGGlyph>(repeating: 0, count: chars.count)
        guard CTFontGetGlyphsForCharacters(font, &chars, &glyphs, chars.count) else {
            return false
        }
        var uniqueGlyphs = Set<CGGlyph>()
        uniqueGlyphs.reserveCapacity(glyphs.count)
        for glyph in glyphs {
            if glyph == 0 { return false }
            uniqueGlyphs.insert(glyph)
        }
        return uniqueGlyphs.count == glyphs.count
    }

    /// 根据字族名解析候选窗常规字重与选中字重；字体不存在或为 nil 时回退系统字体。
    @MainActor
    static func resolveCandidateFonts(
        familyName: String?,
        size: CGFloat
    ) -> (regular: NSFont, selected: NSFont) {
        let fallbackRegular = NSFont.systemFont(ofSize: size, weight: .regular)
        let fallbackSelected = NSFont.systemFont(ofSize: size, weight: .medium)
        guard let familyName, !familyName.isEmpty else {
            return (fallbackRegular, fallbackSelected)
        }

        let members = NSFontManager.shared.availableMembers(ofFontFamily: familyName) ?? []
        let uprightCandidates: [(postScriptName: String, weight: Int)] = members.compactMap { row in
            guard row.count >= 4,
                  let psName = row[0] as? String,
                  let weight = row[2] as? Int,
                  let rawTraits = row[3] as? UInt
            else { return nil }
            let traits = NSFontTraitMask(rawValue: rawTraits)
            if traits.contains(.italicFontMask)
                || traits.contains(.condensedFontMask)
                || traits.contains(.expandedFontMask)
            {
                return nil
            }
            return (psName, weight)
        }

        // 优先挑接近 Regular(5) 的直立字重；若无直立信息则按字族描述符构造。
        let regularMember = uprightCandidates.min { lhs, rhs in
            let dl = abs(lhs.weight - 5)
            let dr = abs(rhs.weight - 5)
            return dl != dr ? dl < dr : lhs.weight < rhs.weight
        }
        let regularFont: NSFont
        if let regularMember, let resolved = NSFont(name: regularMember.postScriptName, size: size) {
            regularFont = resolved
        } else if let direct = directFamilyFont(familyName: familyName, size: size) {
            regularFont = direct as NSFont
        } else {
            return (fallbackRegular, fallbackSelected)
        }

        // 选中态尝试同字族 Medium/Semibold (weight 6...8)；没有时优雅回退到 regularFont。
        let mediumCandidates = uprightCandidates.filter { $0.weight >= 6 && $0.weight <= 8 }
        let selectedMember = mediumCandidates.min { lhs, rhs in
            let dl = abs(lhs.weight - 6)
            let dr = abs(rhs.weight - 6)
            return dl != dr ? dl < dr : lhs.weight < rhs.weight
        }
        let selectedFont: NSFont
        if let selectedMember,
           selectedMember.postScriptName != regularMember?.postScriptName,
           let resolved = NSFont(name: selectedMember.postScriptName, size: size)
        {
            selectedFont = resolved
        } else {
            selectedFont = regularFont
        }

        return (regularFont, selectedFont)
    }

    @MainActor
    static func localizedDisplayName(for familyName: String?) -> String {
        guard let familyName, !familyName.isEmpty else { return "跟随系统" }
        guard let font = directFamilyFont(familyName: familyName, size: 14) else {
            return familyName
        }
        return (CTFontCopyLocalizedName(font, kCTFontFamilyNameKey, nil) as String?) ?? familyName
    }
}

/// macOS 端外观偏好设置，即时持久化到 UserDefaults 并缓存解析后的候选字体。
@MainActor
@Observable
final class AppearanceSettings {
    static let shared = AppearanceSettings()

    private enum Keys {
        static let fontFamily = "appearance.candidateFontFamily"
        static let colorScheme = "appearance.candidateColorScheme"
    }

    static let candidateFontSize: CGFloat = 14

    var fontFamilyName: String? {
        didSet {
            guard fontFamilyName != oldValue else { return }
            if let fontFamilyName, !fontFamilyName.isEmpty {
                defaults.set(fontFamilyName, forKey: Keys.fontFamily)
            } else {
                defaults.removeObject(forKey: Keys.fontFamily)
            }
            refreshFontCache()
            onChange?()
        }
    }

    var colorScheme: CandidateColorScheme {
        didSet {
            guard colorScheme != oldValue else { return }
            defaults.set(colorScheme.rawValue, forKey: Keys.colorScheme)
            onChange?()
        }
    }

    private(set) var regularFont: NSFont
    private(set) var selectedFont: NSFont

    /// 设置变更时的外部通知钩子（例如刷新正在显示的桌面预览候选窗）。
    @ObservationIgnored var onChange: (() -> Void)?

    @ObservationIgnored private let defaults: UserDefaults

    var isDefault: Bool {
        fontFamilyName == nil && colorScheme == .system
    }

    var currentFontDisplayName: String {
        ChineseFontCatalog.localizedDisplayName(for: fontFamilyName)
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let savedFamily = defaults.string(forKey: Keys.fontFamily)
        let normalizedFamily = (savedFamily?.isEmpty == false) ? savedFamily : nil
        let savedScheme = defaults.string(forKey: Keys.colorScheme)
            .flatMap(CandidateColorScheme.init(rawValue:)) ?? .system

        self.fontFamilyName = normalizedFamily
        self.colorScheme = savedScheme
        let resolved = ChineseFontCatalog.resolveCandidateFonts(
            familyName: normalizedFamily,
            size: Self.candidateFontSize
        )
        self.regularFont = resolved.regular
        self.selectedFont = resolved.selected
    }

    func resetToDefaults() {
        fontFamilyName = nil
        colorScheme = .system
    }

    func palette(isDark: Bool) -> CandidatePalette {
        colorScheme.palette(isDark: isDark)
    }

    private func refreshFontCache() {
        let resolved = ChineseFontCatalog.resolveCandidateFonts(
            familyName: fontFamilyName,
            size: Self.candidateFontSize
        )
        regularFont = resolved.regular
        selectedFont = resolved.selected
    }
}
