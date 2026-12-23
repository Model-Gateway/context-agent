import AppKit
import CoreText
import SwiftUI

/// The app's typefaces: Inter for the interface and Geist Mono for code, both
/// bundled (`Resources/Fonts`, SIL Open Font License). Change `ui` and `code`
/// here to change them everywhere. SF Symbols keep `.system(size:)`, which
/// sizes them as Apple draws them, and so does the terminal, whose programs
/// draw with block characters that Geist Mono lacks.
enum AppFont {
    static let ui = "Inter"
    static let code = "Geist Mono"

    /// Makes the bundled fonts known to this process; call before any view.
    static func register() {
        for name in ["Inter", "Inter-Italic", "GeistMono"] {
            guard let url = Bundle.main.url(forResource: name, withExtension: "ttf") ?? Bundle.main.url(forResource: name, withExtension: "ttf", subdirectory: "Fonts") else {
                BackendLog.debug("font \(name) is missing from the bundle")
                continue
            }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    static func ns(_ family: String, size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        let descriptor = NSFontDescriptor(fontAttributes: [.family: family, .traits: [NSFontDescriptor.TraitKey.weight: weight]])
        if let font = NSFont(descriptor: descriptor, size: size), font.familyName == family { return font }
        return family == code ? .monospacedSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
    }
}

extension Font {
    /// Interface text.
    static func app(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .custom(AppFont.ui, fixedSize: size).weight(weight)
    }

    /// Code, paths and tool output.
    static func code(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .custom(AppFont.code, fixedSize: size).weight(weight)
    }
}
