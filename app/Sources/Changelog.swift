// SPDX-FileCopyrightText: 2026 Open Samandarin Authors
// SPDX-License-Identifier: GPL-2.0-or-later

// Okno Historie změn (otevírá se z okna O aplikaci): obsah CHANGELOG.md
// (česky) nebo CHANGELOG.en.md (anglicky) podle jazyka rozhraní. Makefile
// oba soubory kopíruje do Contents/Resources balíčku.

import AppKit

/// Modální okno s historií změn aplikace (formátovaný text s posuvníkem).
final class ChangelogWindowController: NSWindowController {
    /// Text historie v jazyce rozhraní; nil, když soubor v balíčku chybí.
    private static var markdown: String? {
        let name = Localization.current == "en" ? "CHANGELOG.en" : "CHANGELOG"
        guard let url = Bundle.main.url(forResource: name, withExtension: "md") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// Převede jednoduchý Markdown historie na formátovaný text. Zná jen to, co
    /// historie používá: nadpisy „# “, „## “, „### “, odrážky „- “ a odstavce
    /// (každý na jednom řádku); prázdné řádky jen oddělují bloky.
    /// - Parameter markdown: text souboru s historií
    static func attributed(_ markdown: String) -> NSAttributedString {
        // Styly nadpisů podle úrovně: předpona, velikost písma, mezera před a za, šedá barva.
        let headings: [(prefix: String, size: CGFloat, before: CGFloat, after: CGFloat, dimmed: Bool)] = [
            ("# ", 18, 0, 6, false),
            ("## ", 15, 14, 4, false),
            ("### ", 12, 8, 2, true),
        ]
        let result = NSMutableAttributedString()
        for line in markdown.components(separatedBy: .newlines) where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            let style = NSMutableParagraphStyle()
            style.paragraphSpacing = 6
            var font = NSFont.systemFont(ofSize: 12)
            var color = NSColor.labelColor
            var body = line
            // Typ bloku podle začátku řádku; mezery mezi bloky řeší odstavcový styl.
            if let heading = headings.first(where: { line.hasPrefix($0.prefix) }) {
                body = String(line.dropFirst(heading.prefix.count))
                font = .boldSystemFont(ofSize: heading.size)
                if heading.dimmed { color = .secondaryLabelColor }
                style.paragraphSpacingBefore = heading.before
                style.paragraphSpacing = heading.after
            } else if line.hasPrefix("- ") {
                // Odrážka s odsazením zalomených řádků pod text (ne pod puntík).
                body = "•\t" + line.dropFirst(2)
                style.tabStops = [NSTextTab(textAlignment: .left, location: 14)]
                style.headIndent = 14
                style.paragraphSpacing = 3
            }
            result.append(NSAttributedString(string: body + "\n",
                                             attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style]))
        }
        return result
    }

    init() {
        let window = DialogWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 520),
                                  styleMask: [.titled], backing: .buffered, defer: false)
        window.title = tr("Historie změn")
        super.init(window: window)
        window.onCancel = { [weak self] in self?.closeClicked(nil) }

        // Text jen pro čtení (lze ho označit a zkopírovat) v posuvné oblasti.
        let scroll = NSTextView.scrollableTextView()
        scroll.borderType = .bezelBorder
        if let textView = scroll.documentView as? NSTextView {
            textView.isEditable = false
            textView.textContainerInset = NSSize(width: 10, height: 10)
            let text = Self.markdown ?? tr("Historie změn není k dispozici.")
            textView.textStorage?.setAttributedString(Self.attributed(text))
        }
        let closeButton = DialogButton(title: tr("Zavřít"), target: self, action: #selector(closeClicked(_:)))
        closeButton.keyEquivalent = "\r"

        let content = NSView()
        for view in [scroll, closeButton] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            closeButton.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 12),
            closeButton.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            closeButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 110),
            closeButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
        ])
        window.contentView = content
        window.initialFirstResponder = closeButton
    }

    required init?(coder: NSCoder) {
        fatalError(tr("Není podporováno"))
    }

    /// Zobrazí historii uprostřed obrazovky a počká na zavření
    /// (Zavřít, Enter nebo Escape).
    static func show() {
        let controller = ChangelogWindowController()
        guard let window = controller.window else { return }
        window.center()
        NSApp.runModal(for: window)
        window.orderOut(nil)
    }

    @objc private func closeClicked(_ sender: Any?) {
        NSApp.stopModal()
    }
}
