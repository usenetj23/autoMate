import AppKit
import AutoMateFiles
import SwiftUI

/// Edytor kodu skryptu: `NSTextView` z podświetleniem składni (leksyker `ScriptLexer`), bez inteligentnych cudzysłowów i myślników.
struct CodeEditor: NSViewRepresentable {
    @Binding var text: String
    var language: ScriptLanguage

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.delegate = context.coordinator
        view.isRichText = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.font = Coordinator.font
        view.textContainerInset = NSSize(width: 4, height: 6)
        view.string = text
        scroll.hasVerticalScroller = true
        scroll.borderType = .lineBorder
        context.coordinator.highlight(view, language: language)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        context.coordinator.parent = self
        if view.string != text { view.string = text }
        context.coordinator.highlight(view, language: language)
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        var parent: CodeEditor
        init(_ parent: CodeEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            parent.text = view.string
            highlight(view, language: parent.language)
        }

        func highlight(_ view: NSTextView, language: ScriptLanguage) {
            guard let storage = view.textStorage else { return }
            let full = NSRange(location: 0, length: storage.length)
            storage.beginEditing()
            storage.setAttributes([.font: Self.font, .foregroundColor: NSColor.labelColor], range: full)
            for token in ScriptLexer.tokens(view.string, language: language) {
                let range = NSRange(location: token.range.lowerBound, length: token.range.count)
                guard NSMaxRange(range) <= storage.length else { continue }
                storage.addAttribute(.foregroundColor, value: Self.color(token.kind), range: range)
            }
            storage.endEditing()
        }

        static func color(_ kind: TokenKind) -> NSColor {
            switch kind {
            case .keyword: .systemPink
            case .string: .systemOrange
            case .comment: .systemGreen
            case .number: .systemBlue
            case .variable: .systemTeal
            }
        }
    }
}
