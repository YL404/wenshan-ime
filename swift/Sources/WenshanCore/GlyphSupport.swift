import Foundation
import os
#if canImport(CoreText)
import CoreText
#endif

/// 检测当前设备系统字体能否渲染候选词，过滤会回退为 LastResort（方框问号）的生僻扩展区字符。
/// UTF-8 1~3 字节（全部 BMP 字符，含 CJK 基本区与扩展 A）走无分配快路径直接放行；
/// 仅对 U+10000 及以上辅助平面字符按码点缓存 CoreText 探测结果。
enum GlyphSupport {
    #if canImport(CoreText)
    private static let cache = OSAllocatedUnfairLock(initialState: [UInt32: Bool]())
    private nonisolated(unsafe) static let baseFont: CTFont =
        CTFontCreateUIFontForLanguage(.system, 14, nil)
        ?? CTFontCreateWithName("Helvetica" as CFString, 14, nil)
    #endif

    /// 对 UTF-8 原始字节段做零分配检测：不含 4 字节序列（>= 0xF0）时直接返回 true。
    @inline(__always)
    static func canRenderUTF8(_ raw: UnsafeRawBufferPointer, _ off: Int, _ len: Int) -> Bool {
        #if canImport(CoreText)
        var i = 0
        while i < len {
            if raw[off + i] >= 0xF0 {
                return canRender(decode(raw, off, len))
            }
            i += 1
        }
        return true
        #else
        return true
        #endif
    }

    static func canRender(_ text: String) -> Bool {
        #if canImport(CoreText)
        for scalar in text.unicodeScalars where scalar.value >= 0x10000 {
            if !canRender(scalar) {
                return false
            }
        }
        return true
        #else
        return true
        #endif
    }

    static func canRender(_ scalar: UnicodeScalar) -> Bool {
        #if canImport(CoreText)
        let codePoint = scalar.value
        if codePoint < 0x10000 { return true }
        if let cached = cache.withLock({ $0[codePoint] }) {
            return cached
        }
        let renderable = probeCoreText(scalar)
        cache.withLock { $0[codePoint] = renderable }
        return renderable
        #else
        return true
        #endif
    }

    #if canImport(CoreText)
    private static func probeCoreText(_ scalar: UnicodeScalar) -> Bool {
        let str = String(scalar) as CFString
        let fallback = CTFontCreateForString(
            baseFont, str, CFRange(location: 0, length: CFStringGetLength(str)))
        let name = CTFontCopyPostScriptName(fallback) as String
        if name == "LastResort" || name.hasPrefix(".LastResort") {
            return false
        }
        var utf16 = Array(String(scalar).utf16)
        var glyphs = Array<CGGlyph>(repeating: 0, count: utf16.count)
        return CTFontGetGlyphsForCharacters(fallback, &utf16, &glyphs, utf16.count)
            && glyphs[0] != 0
    }
    #endif
}
