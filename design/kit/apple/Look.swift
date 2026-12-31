import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Colours, sizes, type and timing come from design/tokens.json (Osc.…). What has no name there is here and nowhere else.
enum Measure {
    /// The drawn name in the middle of a navigation bar
    static let nameMark: CGFloat = 23
    /// Osc.Style.note, for the digits in it
    #if os(macOS)
    static let note: CGFloat = 12
    #else
    static let note: CGFloat = 13
    #endif
}

extension Osc.Motion {
    /// Something that is there already changes its place or its shape: the curve of `page` in the time of `move`
    static let shift = page.speed(pageTime / moveTime)
}

/// A sentence in the middle of a page or beside a button. One line if it is short, otherwise lines of about the same length, broken where one would pause.
/// The system fills the first line and leaves one word for the last, and in Chinese it cuts words in half.
struct Sentence: View {
    let text: String
    /// Set the numbers in it in the shared digits. Only for Osc.Style.note
    var digits = false
    var align = HorizontalAlignment.center

    var body: some View {
        let ways = Lines.ways(text)
        ViewThatFits(in: .horizontal) {
            ForEach(ways, id: \.self) { lines in
                VStack(alignment: align, spacing: 0) { ForEach(lines, id: \.self) { words($0).lineLimit(1) } }.accessibilityElement(children: .ignore).accessibilityLabel(Text(verbatim: text)).accessibilityAddTraits(.isStaticText)
            }
            words(text)
        }
        .multilineTextAlignment(align == .center ? .center : .leading)
    }

    private func words(_ s: String) -> Text {
        let s = s.replacingOccurrences(of: "Wi-Fi", with: "Wi\u{2011}Fi") // or a line may end after the hyphen
        if !digits { return Text(verbatim: s) }
        #if os(iOS)
        let font = OscFont.numerals(UIFontMetrics(forTextStyle: .footnote).scaledValue(for: Measure.note))
        #else
        let font = OscFont.numerals(Measure.note)
        #endif
        var all = AttributedString(), run = "", number = false
        func flush() { var p = AttributedString(run); if number { p.font = font }; all += p; run = "" }
        for ch in s { let n = ch.isNumber || ch == "." && number; if n != number { flush(); number = n }; run.append(ch) }
        flush(); return Text(all)
    }
}

/// Where a sentence may be broken, and where it is best to
enum Lines {
    /// About 40 letters or 17 Chinese characters are enough for one line
    static let most = 40.0
    private static let wide = most / 17
    private static let ends: Set<Character> = ["。", "？", "！", ".", "?", "!"], rests: Set<Character> = ["，", "；", "：", ",", ";", ":"]
    /// A line that ends with one of these reads as if something was missing
    private static let small: Set<String> = ["a", "an", "the", "and", "or", "of", "on", "in", "at", "to", "for", "is", "are", "it", "if", "as", "by", "with", "this", "that", "its", "your", "when"]

    private static func chinese(_ c: Character) -> Bool { c.unicodeScalars.contains { (0x2E80...0x9FFF).contains($0.value) || (0xFF00...0xFFEF).contains($0.value) } }
    static func length(_ s: String) -> Double { s.reduce(0) { $0 + (chinese($1) ? wide : 1) } }

    /// The ways to set it, the one with the fewest lines first. The view takes the first that fits
    static func ways(_ s: String) -> [[String]] {
        let c = Array(s), zh = c.contains(where: chinese); var quoted = Set<Int>(), open: Int?
        for (i, x) in c.enumerated() { if x == "“" || x == "「" { open = i } else if x == "”" || x == "」", let o = open { if i - o < 20 { quoted.formUnion(o + 1...i) }; open = nil } } // a name stays in one piece
        func after(_ i: Int) -> Character { c[i - 1] == " " && i > 1 ? c[i - 2] : c[i - 1] }
        // Chinese only after a comma or a full stop: nothing else says where a word ends. A full stop inside a number or an address is not the end of anything
        let cuts = c.indices.dropFirst().filter { i in !quoted.contains(i) && ((ends.contains(after(i)) || rests.contains(after(i))) && (!after(i).isASCII || c[i - 1] == " ") || !zh && c[i - 1] == " ") }
        func piece(_ a: Int, _ b: Int) -> String { String(c[a..<b]).trimmingCharacters(in: .whitespaces) }
        func cost(_ l: String) -> Double { let n = length(l); return n > most + 3 ? n + 10 : n }
        /// Best after a full stop, good after a comma
        func price(_ l: String) -> Double { guard let e = l.last else { return 0 }; return ends.contains(e) ? -30 : (rests.contains(e) ? -9 : small.contains(l.split(separator: " ").last?.lowercased() ?? "") ? 4 : 0) + (length(l) < 9 ? 9 : 0) }
        func best(_ n: Int) -> [String]? {
            var least = Double.infinity, found: [String]?
            func go(_ from: Int, _ lines: [String], _ worst: Double, _ sum: Double) {
                if lines.count == n - 1 { let l = piece(from, c.count), w = max(worst, cost(l)) + sum; if !l.isEmpty, w < least { least = w; found = lines + [l] }; return }
                for i in cuts where i > from { let l = piece(from, i); if !l.isEmpty { go(i, lines + [l], max(worst, cost(l)), sum + price(l)) } }
            }
            go(0, [], 0, 0); return found
        }
        let one = length(s) <= most + 1 && !cuts.contains { ends.contains(after($0)) } ? [[s]] : [], all = one + [2, 3].compactMap(best)
        return all.isEmpty ? [[s]] : all
    }
}

extension View {
    func style(_ f: Font, _ c: Color = Osc.Paint.ink) -> some View { font(f).foregroundStyle(c) }
}

/// Words that replace other words: the old ones go one way and out, and only when they are gone the new ones come in from the other side
private struct Swap: ViewModifier {
    let words: String, way: CGSize
    @Environment(\.accessibilityReduceMotion) private var still
    func body(content: Content) -> some View {
        let w = still ? .zero : way
        content.id(words).transition(.asymmetric(insertion: .offset(CGSize(width: -w.width, height: -w.height)).combined(with: .opacity).animation(Osc.Motion.move.delay(Osc.Motion.leaveTime)), removal: .offset(w).combined(with: .opacity).animation(Osc.Motion.leave)))
    }
}
extension View {
    /// Put it on a text whose words change, inside a ZStack so that old and new share the place. `song`: 1 for the next one, which pushes the old one out to the left, -1 for the previous
    func swaps(_ words: String, song: Int? = nil) -> some View { modifier(Swap(words: words, way: song.map { CGSize(width: -Osc.Feel.songShift * CGFloat($0), height: 0) } ?? CGSize(width: 0, height: -Osc.Feel.wordShift))) }
}

#if os(iOS)
extension Icon {
    /// The same drawing as a picture, for the places where the system wants one: toolbars and menus
    @MainActor static func picture(_ n: Name, size: CGFloat = Osc.Size.icon) -> Image {
        let r = ImageRenderer(content: Icon(n, size: size).foregroundStyle(.black)); r.scale = 3
        return Image(uiImage: (r.uiImage ?? UIImage()).withRenderingMode(.alwaysTemplate))
    }
}
#endif
