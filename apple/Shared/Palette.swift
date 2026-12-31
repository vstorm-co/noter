import SwiftUI

// AppKit and UIKit have the same classes for text under different names.
#if os(macOS)
import AppKit
typealias PlatformColor = NSColor
typealias PlatformFont = NSFont
typealias PlatformFontDescriptor = NSFontDescriptor
typealias PlatformImage = NSImage
typealias PlatformPath = NSBezierPath
typealias PlatformTextEdits = NSTextStorageEditActions
#else
import UIKit
typealias PlatformColor = UIColor
typealias PlatformFont = UIFont
typealias PlatformFontDescriptor = UIFontDescriptor
typealias PlatformImage = UIImage
typealias PlatformPath = UIBezierPath
typealias PlatformTextEdits = NSTextStorage.EditActions
#endif

/// Neutral greys and one blue accent. Red is reserved for recording and the current time.
nonisolated enum Theme {
    static let content = dynamic(0xFFFFFF, 0x17181A)
    static let sidebar = dynamic(0xF6F6F7, 0x1D1E21)
    static let panel = dynamic(0xF7F7F8, 0x121315)
    static let block = dynamic(0xF4F4F6, 0x212225)
    static let text = dynamic(0x17181A, 0xECECEE)
    static let secondary = dynamic(0x55585F, 0xB4B7BD)
    static let ring = dynamic(0xB4B7BD, 0x6B6E75)
    static let line = dynamic(0xE8E8EB, 0x2B2C30)
    static let selection = dynamic(0xE9E9EC, 0x2C2D31)
    /// The chosen part of a switch, above its track.
    static let raised = dynamic(0xFFFFFF, 0x3D3F45)
    static let accent = dynamic(0x2559D6, 0x8FB0FF)
    static let added = dynamic(0xE4EDFF, 0x20304D)
    static let removed = dynamic(0xF0F0F1, 0x26272A)

    /// Quiet colours for code. They appear only inside a block of it.
    static func code(_ kind: CodeColors.Kind) -> PlatformColor {
        switch kind {
        case .comment: codeComment
        case .string: codeString
        case .number: codeNumber
        case .keyword: accent
        case .name: codeName
        }
    }
    private static let codeComment = dynamic(0x7C8088, 0x8A8E96)
    private static let codeString = dynamic(0x27734F, 0x8CCBA9)
    private static let codeNumber = dynamic(0x9A5217, 0xE5B084)
    private static let codeName = dynamic(0x6A48A8, 0xC0A8F0)

    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> PlatformColor {
        #if os(macOS)
        PlatformColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? rgb(dark) : rgb(light) }
        #else
        PlatformColor { $0.userInterfaceStyle == .dark ? rgb(dark) : rgb(light) }
        #endif
    }

    private static func rgb(_ hex: UInt32) -> PlatformColor {
        let part = { (shift: UInt32) in CGFloat((hex >> shift) & 0xFF) / 255 }
        #if os(macOS)
        return PlatformColor(srgbRed: part(16), green: part(8), blue: part(0), alpha: 1)
        #else
        return PlatformColor(red: part(16), green: part(8), blue: part(0), alpha: 1)
        #endif
    }
}

extension Color {
    init(_ color: KeyPath<Theme.Type, PlatformColor>) {
        #if os(macOS)
        self.init(nsColor: Theme.self[keyPath: color])
        #else
        self.init(uiColor: Theme.self[keyPath: color])
        #endif
    }
}
