import SwiftUI

/// Draws checkboxes, bullets, blocks and pictures over plain text.
nonisolated final class MarkdownLayoutManager: NSLayoutManager {
    /// Widgets whose characters are shown because the caret is inside them.
    var revealedWidget: NSRange?
    /// The paragraph with the caret, which shows its Markdown.
    var active = NSRange(location: NSNotFound, length: 0)
    /// The paragraph that is being heard.
    var spoken: NSRange?
    /// Lines that another program just wrote, and how strongly they are tinted.
    var fresh: (lines: [NSRange], strength: CGFloat) = ([], 0)
    /// Characters of folded sections, in order. They take no room and nothing is drawn for them.
    var folds: [NSRange] = []
    /// How much larger than standard the text is.
    var scale: CGFloat = 1

    /// What is drawn for an attribute, without the parts that are folded.
    func enumerate(_ name: NSAttributedString.Key, in characters: NSRange, _ draw: (Any?, NSRange) -> Void) {
        textStorage?.enumerateAttribute(name, in: characters) { value, part, _ in
            if value != nil, fold(around: part.location) == nil { draw(value, part) }
        }
    }

    /// A section folded at the very end of a note would leave an empty line behind.
    override func setExtraLineFragmentRect(_ rect: CGRect, usedRect used: CGRect, textContainer container: NSTextContainer) {
        let isFolded = folds.last.map { NSMaxRange($0) == textStorage?.length } ?? false
        super.setExtraLineFragmentRect(isFolded ? CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 0) : rect, usedRect: isFolded ? CGRect(x: used.minX, y: used.minY, width: 0, height: 0) : used, textContainer: container)
    }

    override func drawBackground(forGlyphRange glyphs: NSRange, at origin: CGPoint) {
        guard let storage = textStorage, let container = textContainers.first else { return }
        let characters = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        enumerate(.block, in: characters) { value, part in
            guard value != nil else { return }
            var run = NSRange()
            storage.attribute(.block, at: part.location, longestEffectiveRange: &run, in: NSRange(location: 0, length: storage.length))
            let area = blockRect(of: run, width: container.size.width).offsetBy(dx: origin.x, dy: origin.y)
            Theme.block.setFill()
            PlatformPath.rounded(area, 10).fill()
        }
        #if os(iOS)
        drawMarks(at: origin, margin: 0)
        drawFolds(in: characters, at: origin, arrows: arrows(in: characters))
        #endif
        enumerate(.pill, in: characters) { value, part in
            guard let color = value as? PlatformColor else { return }
            let run = glyphRange(forCharacterRange: part, actualCharacterRange: nil)
            color.setFill()
            enumerateEnclosingRects(forGlyphRange: run, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { rect, _ in
                let glyph = self.glyphIndex(for: CGPoint(x: rect.midX, y: rect.midY), in: container)
                let baseline = self.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + self.location(forGlyphAt: glyph).y
                let area = CGRect(x: rect.minX - 2, y: baseline - 16 * self.scale, width: rect.width + 4, height: 21 * self.scale).offsetBy(dx: origin.x, dy: origin.y)
                PlatformPath.rounded(area, 5).fill()
            }
        }
        drawTables(in: characters, at: origin)
        super.drawBackground(forGlyphRange: glyphs, at: origin)
        enumerate(.rule, in: characters) { value, part in
            guard value != nil, active.location == NSNotFound || !active.contains(part.location) else { return }
            let line = lineFragmentRect(forGlyphAt: glyphIndexForCharacter(at: part.location), effectiveRange: nil)
            Theme.ring.withAlphaComponent(0.5).setFill()
            PlatformPath(rect: CGRect(x: origin.x, y: origin.y + line.midY.rounded(), width: container.size.width, height: 1)).fill()
        }
        enumerate(.picture, in: characters) { value, range in
            guard let image = value as? PlatformImage else { return }
            let last = glyphIndexForCharacter(at: NSMaxRange(range) - 1)
            let used = lineFragmentUsedRect(forGlyphAt: last, effectiveRange: nil)
            let size = MarkdownStyle.pictureSize(image, width: container.size.width)
            let frame = CGRect(origin: CGPoint(x: origin.x, y: origin.y + used.maxY + 6), size: size)
            image.draw(in: frame, corner: 8)
        }
    }

    /// The lines that are new and the paragraph that is heard. The system clips a background to the text, so on the Mac the
    /// view draws them, with a margin.
    func drawMarks(at origin: CGPoint, margin: CGFloat) {
        guard let storage = textStorage, let container = textContainers.first else { return }
        func draw(_ lines: NSRange, _ color: PlatformColor) {
            guard lines.length > 0, NSMaxRange(lines) <= storage.length else { return }
            color.setFill()
            PlatformPath.rounded(blockRect(of: lines, width: container.size.width).insetBy(dx: -margin, dy: -2).offsetBy(dx: origin.x, dy: origin.y), 7).fill()
        }
        fresh.lines.forEach { draw($0, Theme.added.withAlphaComponent(fresh.strength)) }
        if let spoken { draw(spoken, Theme.selection) }
    }

    private func blockRect(of run: NSRange, width: CGFloat) -> CGRect {
        let first = glyphIndexForCharacter(at: run.location)
        let last = glyphIndexForCharacter(at: NSMaxRange(run) - 1)
        let (top, bottom) = (lineFragmentRect(forGlyphAt: first, effectiveRange: nil), lineFragmentRect(forGlyphAt: last, effectiveRange: nil))
        return CGRect(x: 0, y: top.minY, width: width, height: bottom.maxY - top.minY)
    }

    override func drawGlyphs(forGlyphRange glyphs: NSRange, at origin: CGPoint) {
        super.drawGlyphs(forGlyphRange: glyphs, at: origin)
        let characters = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        enumerate(.widget, in: characters) { value, range in
            guard let kind = (value as? Int).flatMap(Widget.init), revealedWidget?.location != range.location else { return }
            draw(kind, in: widgetRect(at: range.location).offsetBy(dx: origin.x, dy: origin.y))
        }
        enumerate(.date, in: characters) { value, range in
            guard let label = value as? FieldLabel, active.location == NSNotFound || !active.contains(range.location) else { return }
            draw(label, at: range.location, origin: origin)
        }
    }

    static func dateFont(scale: CGFloat) -> PlatformFont { .systemFont(ofSize: 14 * scale, weight: .medium) }

    static func dateWidth(_ label: FieldLabel, scale: CGFloat = 1) -> CGFloat {
        (label.text as NSString).size(withAttributes: [.font: dateFont(scale: scale)]).width.rounded(.up) + 25 * scale
    }

    private func draw(_ label: FieldLabel, at character: Int, origin: CGPoint) {
        let glyph = glyphIndexForCharacter(at: character)
        let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let place = location(forGlyphAt: glyph)
        let (x, baseline) = (origin.x + line.minX + place.x + 6 * scale, origin.y + line.minY + place.y)
        let color = label.quiet ? Theme.secondary : Theme.accent
        if let icon = PlatformImage.symbol(label.symbol, size: 12 * scale, color: color) {
            icon.draw(in: CGRect(x: x, y: baseline - 5 * scale - icon.size.height / 2, width: icon.size.width, height: icon.size.height), corner: 0)
        }
        let font = Self.dateFont(scale: scale)
        (label.text as NSString).draw(at: CGPoint(x: x + 19 * scale, y: baseline - font.ascender), withAttributes: [.font: font, .foregroundColor: color])
    }

    /// The circle itself, in the container's coordinates.
    func widgetRect(at character: Int) -> CGRect {
        let glyph = glyphIndexForCharacter(at: character)
        let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let place = location(forGlyphAt: glyph)
        let middle = line.minY + place.y - MarkdownStyle.size * scale * 0.35
        return CGRect(x: line.minX + place.x, y: middle - 9 * scale, width: 18 * scale, height: 18 * scale)
    }

    private func draw(_ kind: Widget, in rect: CGRect) {
        switch kind {
        case .bullet:
            Theme.secondary.setFill()
            PlatformPath(ovalIn: CGRect(x: rect.minX + 6 * scale, y: rect.midY - 2.5 * scale, width: 5 * scale, height: 5 * scale)).fill()
        case .open:
            Theme.ring.setStroke()
            let circle = PlatformPath(ovalIn: rect.insetBy(dx: 0.75, dy: 0.75))
            circle.lineWidth = 1.5
            circle.stroke()
        case .done:
            Theme.secondary.setFill()
            PlatformPath(ovalIn: rect).fill()
            Theme.content.setStroke()
            let tick = PlatformPath()
            tick.move(to: CGPoint(x: rect.minX + 4.8 * scale, y: rect.midY + 0.3 * scale))
            tick.addLine(to: CGPoint(x: rect.minX + 7.5 * scale, y: rect.midY + 3 * scale))
            tick.addLine(to: CGPoint(x: rect.maxX - 4.6 * scale, y: rect.midY - 3 * scale))
            (tick.lineWidth, tick.lineCapStyle, tick.lineJoinStyle) = (1.7 * scale, .round, .round)
            tick.stroke()
        }
    }
}

extension NSLayoutManager {
    /// The baseline that leaves the same room above and below the letters of a line.
    func middleBaseline(of font: PlatformFont, height: CGFloat) -> CGFloat {
        #if os(macOS)
        height - defaultLineHeight(for: font) + defaultBaselineOffset(for: font) - (height - (font.ascender - font.descender)) / 2
        #else
        (height + font.ascender + font.descender) / 2
        #endif
    }
}

// MARK: Drawing in both systems

nonisolated extension PlatformPath {
    static func clipped(to rect: CGRect, _ draw: () -> Void) {
        #if os(macOS)
        NSGraphicsContext.saveGraphicsState()
        PlatformPath(rect: rect).addClip()
        draw()
        NSGraphicsContext.restoreGraphicsState()
        #else
        let context = UIGraphicsGetCurrentContext()
        context?.saveGState()
        PlatformPath(rect: rect).addClip()
        draw()
        context?.restoreGState()
        #endif
    }

    static func rounded(_ rect: CGRect, _ radius: CGFloat) -> PlatformPath {
        #if os(macOS)
        PlatformPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        #else
        PlatformPath(roundedRect: rect, cornerRadius: radius)
        #endif
    }

    #if os(macOS)
    func addLine(to point: CGPoint) { line(to: point) }
    #endif
}

nonisolated extension PlatformImage {
    static func symbol(_ name: String, size: CGFloat, color: PlatformColor) -> PlatformImage? {
        #if os(macOS)
        let look = PlatformImage.SymbolConfiguration(pointSize: size, weight: .medium).applying(.init(paletteColors: [color]))
        return PlatformImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(look)
        #else
        let look = PlatformImage.SymbolConfiguration(pointSize: size, weight: .medium)
        return PlatformImage(systemName: name, withConfiguration: look)?.withTintColor(color, renderingMode: .alwaysOriginal)
        #endif
    }

    func draw(in rect: CGRect, corner: CGFloat) {
        #if os(macOS)
        NSGraphicsContext.saveGraphicsState()
        if corner > 0 { PlatformPath.rounded(rect, corner).addClip() }
        draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        #else
        let context = UIGraphicsGetCurrentContext()
        context?.saveGState()
        if corner > 0 { PlatformPath.rounded(rect, corner).addClip() }
        draw(in: rect)
        context?.restoreGState()
        #endif
    }
}
