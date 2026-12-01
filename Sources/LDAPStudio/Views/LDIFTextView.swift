import AppKit
import LDAPKit
import SwiftUI

/// Editor de texto para LDIF: realce de sintaxe, números de linha, marcação de linhas com erro e
/// sem substituições automáticas (aspas/traços "inteligentes" corromperiam o LDIF).
struct LDIFTextView: NSViewRepresentable {
    @Binding var text: String
    /// Linhas (1-based) com erro de sintaxe.
    var errorLines: Set<Int>
    /// Pedido de rolagem/seleção para uma linha; o id muda a cada pedido.
    var goTo: GoToLine?
    var onSelection: (Selection) -> Void

    struct GoToLine: Equatable {
        let id = UUID()
        let line: Int
    }

    struct Selection: Equatable {
        var line: Int
        var column: Int
        /// Linhas cobertas pela seleção (1-based).
        var lines: ClosedRange<Int>
        var hasSelection: Bool
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let tv = scroll.documentView as! NSTextView
        tv.isRichText = false
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isGrammarCheckingEnabled = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.isAutomaticDataDetectionEnabled = false
        tv.smartInsertDeleteEnabled = false
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.font = Coordinator.font
        tv.textColor = .labelColor
        tv.backgroundColor = .textBackgroundColor
        tv.textContainerInset = NSSize(width: 4, height: 6)
        tv.delegate = context.coordinator
        tv.textStorage?.delegate = context.coordinator
        tv.setAccessibilityLabel("Editor LDIF")
        // Sem quebra de linha: LDIF é orientado a linhas.
        tv.isHorizontallyResizable = true
        tv.textContainer?.widthTracksTextView = false
        tv.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        scroll.hasHorizontalScroller = true

        let ruler = LineNumberRuler(textView: tv)
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        context.coordinator.ruler = ruler

        tv.string = text
        context.coordinator.highlightAll(tv)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let tv = scroll.documentView as! NSTextView
        context.coordinator.parent = self
        if tv.string != text {
            let sel = tv.selectedRange()
            tv.string = text
            context.coordinator.highlightAll(tv)
            tv.setSelectedRange(NSRange(location: min(sel.location, (text as NSString).length), length: 0))
        }
        context.coordinator.ruler?.errorLines = errorLines
        context.coordinator.markErrors(tv, errorLines)
        if let g = goTo, g != context.coordinator.lastGoTo {
            context.coordinator.lastGoTo = g
            context.coordinator.select(line: g.line, in: tv)
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
        nonisolated(unsafe) static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        var parent: LDIFTextView
        weak var ruler: LineNumberRuler?
        var lastGoTo: GoToLine?
        private var markedErrors: Set<Int> = []

        init(_ parent: LDIFTextView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
            ruler?.needsDisplay = true
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            let ns = tv.string as NSString
            let sel = tv.selectedRange()
            func line(at loc: Int) -> Int {
                var n = 1
                var i = 0
                let end = min(loc, ns.length)
                while i < end {
                    let r = ns.range(of: "\n", options: [], range: NSRange(location: i, length: end - i))
                    if r.location == NSNotFound { break }
                    n += 1; i = r.location + 1
                }
                return n
            }
            let l = line(at: sel.location)
            let lineStart = ns.lineRange(for: NSRange(location: min(sel.location, ns.length), length: 0)).location
            let endLoc = sel.length > 0 ? max(sel.location, sel.location + sel.length - 1) : sel.location
            parent.onSelection(Selection(line: l, column: sel.location - lineStart + 1,
                                         lines: l...max(l, line(at: endLoc)), hasSelection: sel.length > 0))
        }

        // Realce incremental: só as linhas editadas.
        func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                         range editedRange: NSRange, changeInLength delta: Int) {
            guard editedMask.contains(.editedCharacters) else { return }
            let ns = textStorage.string as NSString
            let lines = ns.lineRange(for: editedRange)
            highlight(textStorage, in: lines)
        }

        func highlightAll(_ tv: NSTextView) {
            guard let ts = tv.textStorage else { return }
            ts.beginEditing()
            highlight(ts, in: NSRange(location: 0, length: ts.length))
            ts.endEditing()
        }

        private func highlight(_ ts: NSTextStorage, in range: NSRange) {
            let ns = ts.string as NSString
            ts.setAttributes([.font: Self.font, .foregroundColor: NSColor.labelColor], range: range)
            var loc = range.location
            let end = NSMaxRange(range)
            while loc < end {
                let lr = ns.lineRange(for: NSRange(location: loc, length: 0))
                var content = lr
                // Sem o \n final.
                while content.length > 0, let c = Unicode.Scalar(ns.character(at: NSMaxRange(content) - 1)),
                      c == "\n" || c == "\r" { content.length -= 1 }
                for t in LDIFSyntax.tokens(line: ns.substring(with: content)) {
                    let r = NSRange(location: content.location + t.range.location, length: t.range.length)
                    ts.addAttributes(Self.attributes(t.kind), range: r)
                }
                if NSMaxRange(lr) <= loc { break }
                loc = NSMaxRange(lr)
            }
        }

        static func attributes(_ k: LDIFSyntax.Kind) -> [NSAttributedString.Key: Any] {
            switch k {
            case .comment:
                return [.foregroundColor: NSColor.secondaryLabelColor,
                        .font: NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)]
            case .keyword: return [.foregroundColor: NSColor.systemPurple, .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)]
            case .attribute: return [.foregroundColor: NSColor.systemBlue]
            case .separator: return [.foregroundColor: NSColor.tertiaryLabelColor]
            case .value, .continuation: return [.foregroundColor: NSColor.labelColor]
            case .dnValue: return [.foregroundColor: NSColor.systemOrange]
            case .base64Value, .urlValue: return [.foregroundColor: NSColor.systemTeal]
            case .error: return [.foregroundColor: NSColor.systemRed, .underlineStyle: NSUnderlineStyle.single.rawValue]
            }
        }

        /// Fundo vermelho claro nas linhas com erro (atributos temporários: não mexem no texto).
        func markErrors(_ tv: NSTextView, _ lines: Set<Int>) {
            guard lines != markedErrors, let lm = tv.layoutManager else { return }
            markedErrors = lines
            let ns = tv.string as NSString
            lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: ns.length))
            for l in lines {
                if let r = range(ofLine: l, in: ns) {
                    lm.addTemporaryAttribute(.backgroundColor, value: NSColor.systemRed.withAlphaComponent(0.15), forCharacterRange: r)
                }
            }
        }

        func select(line: Int, in tv: NSTextView) {
            let ns = tv.string as NSString
            guard let r = range(ofLine: line, in: ns) else { return }
            tv.window?.makeFirstResponder(tv)
            tv.setSelectedRange(NSRange(location: r.location, length: 0))
            tv.scrollRangeToVisible(r)
            tv.showFindIndicator(for: r)
        }

        func range(ofLine line: Int, in ns: NSString) -> NSRange? {
            var n = 1
            var loc = 0
            while n < line {
                let r = ns.range(of: "\n", options: [], range: NSRange(location: loc, length: ns.length - loc))
                if r.location == NSNotFound { return nil }
                loc = r.location + 1
                n += 1
            }
            guard loc <= ns.length else { return nil }
            return ns.lineRange(for: NSRange(location: loc, length: 0))
        }
    }
}

/// Régua com números de linha (e marcação das linhas com erro).
final class LineNumberRuler: NSRulerView {
    weak var textView: NSTextView?
    var errorLines: Set<Int> = [] { didSet { if errorLines != oldValue { needsDisplay = true } } }

    init(textView: NSTextView) {
        self.textView = textView
        super.init(scrollView: textView.enclosingScrollView, orientation: .verticalRuler)
        clientView = textView
        ruleThickness = 40
        NotificationCenter.default.addObserver(self, selector: #selector(redraw), name: NSView.boundsDidChangeNotification,
                                               object: textView.enclosingScrollView?.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(redraw), name: NSText.didChangeNotification, object: textView)
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func redraw() { needsDisplay = true }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
        NSColor.controlBackgroundColor.setFill()
        bounds.fill()
        let ns = tv.string as NSString
        let visible = tv.visibleRect
        let glyphs = lm.glyphRange(forBoundingRect: visible, in: tc)
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        // Número da primeira linha visível.
        var line = 1
        var i = 0
        while i < chars.location {
            let r = ns.range(of: "\n", options: [], range: NSRange(location: i, length: chars.location - i))
            if r.location == NSNotFound { break }
            line += 1; i = r.location + 1
        }
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
                                                     .foregroundColor: NSColor.secondaryLabelColor]
        let errAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .bold),
                                                        .foregroundColor: NSColor.systemRed]
        var loc = chars.location
        let inset = tv.textContainerInset.height
        while loc <= NSMaxRange(chars) {
            let lr = ns.lineRange(for: NSRange(location: min(loc, ns.length), length: 0))
            let g = lm.glyphRange(forCharacterRange: NSRange(location: lr.location, length: 0), actualCharacterRange: nil)
            var lineRect = lm.lineFragmentRect(forGlyphAt: min(g.location, max(lm.numberOfGlyphs - 1, 0)), effectiveRange: nil)
            if ns.length == 0 { lineRect = NSRect(x: 0, y: 0, width: 0, height: 15) }
            let y = lineRect.minY + inset - visible.minY
            let s = "\(line)" as NSString
            let a = errorLines.contains(line) ? errAttrs : attrs
            let size = s.size(withAttributes: a)
            s.draw(at: NSPoint(x: ruleThickness - size.width - 6, y: y + (lineRect.height - size.height) / 2), withAttributes: a)
            if NSMaxRange(lr) <= loc || NSMaxRange(lr) >= ns.length { break }
            loc = NSMaxRange(lr)
            line += 1
        }
    }
}
