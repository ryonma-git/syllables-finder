import CoreGraphics
import CoreText
import Foundation

public enum KanaCardFormat: String, CaseIterable, Sendable {
    case handout, display
}

public enum KanaCardContent: String, CaseIterable, Sendable {
    case kanaOnly, bilingual
}

public enum KanaCardPDF {
    public static func render(_ cards: KanaCardSheet, format: KanaCardFormat,
                              content: KanaCardContent = .kanaOnly) throws -> Data {
        let output = NSMutableData()
        let a4 = CGSize(width: 595.28, height: 841.89)
        let size = format == .handout ? a4 : CGSize(width: a4.height, height: a4.width)
        var box = CGRect(origin: .zero, size: size)
        guard let consumer = CGDataConsumer(data: output),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let page = CardPainter(context: context, size: size)
        switch (content, format) {
        case (.kanaOnly, .handout): page.handout(cards)
        case (.kanaOnly, .display): page.display(cards)
        case (.bilingual, .handout): page.bilingualHandout(cards)
        case (.bilingual, .display): page.bilingualDisplay(cards)
        }
        context.closePDF()
        return output as Data
    }
}

private enum Ink {
    static func color(_ r: Int, _ g: Int, _ b: Int) -> CGColor {
        CGColor(srgbRed: CGFloat(r)/255, green: CGFloat(g)/255, blue: CGFloat(b)/255, alpha: 1)
    }
    static let navy = color(34, 57, 77), pine = color(29, 108, 96), red = color(178, 59, 76)
    static let mint = color(225, 244, 236), pink = color(255, 235, 229), gold = color(245, 181, 69)
    static let blue = color(91, 168, 158), coral = color(235, 128, 104), white = color(255, 255, 255)
}

private struct CardType {
    let size: CGFloat
    let font: CTFont
    private let english: Bool

    init(_ size: CGFloat) {
        self.size = size
        english = false
        let rounded = CTFontCreateWithName("HiraMaruProN-W4" as CFString, size, nil)
        font = CTFontCopyPostScriptName(rounded) as String == "HiraMaruProN-W4"
            ? rounded : CTFontCreateWithName("HiraginoSans-W6" as CFString, size, nil)
    }

    init(english size: CGFloat) {
        self.size = size
        english = true
        font = CTFontCreateWithName("AvenirNext-DemiBold" as CFString, size, nil)
    }

    func attributed(_ text: String, color: CGColor = Ink.navy) -> NSAttributedString {
        if english {
            return NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
                NSAttributedString.Key(kCTLigatureAttributeName as String): 0
            ])
        }
        return NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            NSAttributedString.Key(kCTStrokeWidthAttributeName as String): -1.65
        ])
    }

    func width(_ text: String) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(attributed(text)), nil, nil, nil))
    }

    // Keep an ordinary singing group together. Inside a group, prefer spaces. Only an
    // unbroken word wider than the entire card goes through Japanese text line breaking.
    func wrap(_ groups: [String], to limit: CGFloat, balance: Bool = false) -> [String] {
        var result: [String] = [], current = ""
        func flush() {
            if !current.isEmpty { result.append(current); current = "" }
        }
        func append(_ text: String) {
            let combined = current.isEmpty ? text : current + " " + text
            if width(combined) <= limit { current = combined }
            else { flush(); current = text }
        }
        for group in groups {
            let words = group.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard !words.isEmpty else { continue }
            let normalized = words.joined(separator: " ")
            if width(normalized) <= limit { append(normalized); continue }
            flush()
            for word in words {
                if width(word) <= limit { append(word); continue }
                flush()
                let string = word as NSString
                let typesetter = CTTypesetterCreateWithAttributedString(attributed(word))
                var offset = 0
                while offset < string.length {
                    let length = max(string.rangeOfComposedCharacterSequence(at: offset).length,
                                     CTTypesetterSuggestLineBreak(typesetter, offset, Double(limit)))
                    current = string.substring(with: NSRange(location: offset, length: length))
                    offset += length
                    if offset < string.length { flush() }
                }
            }
            flush() // A punctuation boundary ends this multi-line singing group.
        }
        flush()
        // Balance two lines at punctuation when available, otherwise at a word boundary.
        if balance, result.count == 2 {
            let units = groups.count == 1 ? groups[0].split(whereSeparator: { $0.isWhitespace }).map(String.init) : groups
            guard units.count > 1 else { return result }
            var difference = CGFloat.greatestFiniteMagnitude
            for split in 1..<units.count {
                let left = units[..<split].joined(separator: " "), right = units[split...].joined(separator: " ")
                let a = width(left), b = width(right)
                if max(a,b) <= limit, abs(a-b) < difference {
                    difference = abs(a-b)
                    result = [left,right]
                }
            }
        }
        return result
    }
}

private struct CardRow {
    let text: String
    let startsPhrase: Bool
    let startsGroup: Bool
}

private final class CardPainter {
    let c: CGContext
    let size: CGSize

    init(context: CGContext, size: CGSize) {
        c = context
        self.size = size
    }

    private func begin() {
        c.beginPDFPage(nil)
        c.saveGState()
        c.translateBy(x: 0, y: size.height)
        c.scaleBy(x: 1, y: -1)
        c.setLineCap(.round)
        c.setLineJoin(.round)
    }

    private func end() { c.restoreGState(); c.endPDFPage() }

    private func text(_ value: String, _ type: CardType, x: CGFloat, centerY: CGFloat,
                      color: CGColor = Ink.navy) {
        let line = CTLineCreateWithAttributedString(type.attributed(value, color: color))
        c.saveGState()
        // The monochrome Japanese glyph em box is centred a little above the baseline.
        c.translateBy(x: x, y: centerY + type.size * 0.35)
        c.scaleBy(x: 1, y: -1)
        c.textMatrix = .identity
        c.textPosition = .zero
        CTLineDraw(line, c)
        c.restoreGState()
    }

    func handout(_ sheet: KanaCardSheet) {
        let body = CardType(22), titleWidth = size.width - 160, bottom = size.height - 27
        let largeTitle = CardType(40)
        let title = largeTitle.width(sheet.title) <= titleWidth ? largeTitle : CardType(29)
        let titleLines = title.wrap([sheet.title], to: titleWidth)
        var top: CGFloat = 24
        func start(_ repeatHeader: Bool) {
            begin()
            top = 24
            if repeatHeader, titleLines.count == 1 {
                text(titleLines[0], title, x: 37, centerY: 56, color: Ink.red)
                motif(0, center: CGPoint(x: size.width-70,y: 53), scale: 0.90)
                top = 91
            }
        }
        start(true)
        if titleLines.count > 1 {
            motif(0, center: CGPoint(x: size.width-70,y: 54), scale: 0.90)
            for line in titleLines {
                if top + 42 > bottom { end(); start(false) }
                text(line, title, x: 37, centerY: top+21, color: Ink.red)
                top += 42
            }
            top += 12
        }

        for (section, part) in sheet.sections.enumerated() {
            let rows = part.phrases.enumerated().flatMap { index, phrase in
                body.wrap(phrase, to: size.width-138, balance: true).enumerated().map { position, value in
                    CardRow(text: value, startsPhrase: position == 0,
                            startsGroup: position == 0 && index.isMultiple(of: 4))
                }
            }
            let lineStep: CGFloat = 35, inset: CGFloat = 12, groupGap: CGFloat = 6
            let freshTop: CGFloat = titleLines.count == 1 ? 91 : 24
            func fit(from start: Int, available: CGFloat) -> Int {
                var height = 2*inset
                var stop = start
                while stop < rows.count {
                    height += lineStep + (stop > start && rows[stop].startsGroup ? groupGap : 0)
                    if height > available { break }
                    stop += 1
                }
                return stop
            }
            var startRow = 0
            while startRow < rows.count {
                var stop = fit(from: startRow, available: bottom-top)
                if stop < rows.count, top > freshTop,
                   stop-startRow < 4 || fit(from: startRow, available: bottom-freshTop) == rows.count {
                    // A section that fits intact on the next sheet need not have a tiny first ticket.
                    end(); start(true)
                    stop = fit(from: startRow, available: bottom-top)
                }
                if stop < rows.count {
                    // Leave enough lines for a usable continuation. Prefer a complete lyric
                    // phrase at the page break, even when its last words wrap to another row.
                    stop = min(stop, max(startRow+1,rows.count-4))
                    if let boundary = (startRow+1...stop).last(where: { rows[$0].startsPhrase }),
                       boundary-startRow >= 4 {
                        stop = boundary
                    }
                }
                let fragment = rows[startRow..<stop]
                let groups = fragment.dropFirst().filter(\.startsGroup).count
                let height = 2*inset + CGFloat(fragment.count)*lineStep + CGFloat(groups)*groupGap
                let rect = CGRect(x: 24,y: top,width: size.width-48,height: height)
                ticket(rect, stub: 58, section: section)
                motif(section, center: CGPoint(x: 53,y: rect.midY), scale: 0.57)
                var lineTop = top + inset
                for (i,row) in fragment.enumerated() {
                    if i > 0, row.startsGroup {
                        stroke(CGPoint(x: 99,y: lineTop+groupGap/2), CGPoint(x: rect.maxX-18,y: lineTop+groupGap/2),
                               section.isMultiple(of: 2) ? Ink.mint : Ink.pink, 1.3)
                        lineTop += groupGap
                    }
                    text(row.text, body, x: 98, centerY: lineTop+lineStep/2)
                    lineTop += lineStep
                }
                top += height + 12
                startRow = stop
                if startRow < rows.count { end(); start(true) }
            }
        }
        end()
    }

    func display(_ sheet: KanaCardSheet) {
        let texts = [55,48,42].map { CardType(CGFloat($0)) }
        let textLeft: CGFloat = 200, maxWidth = size.width-textLeft-39
        var slot = 0
        begin()
        for (section,part) in sheet.sections.enumerated() {
            for (index,phrase) in part.phrases.enumerated() {
                var type = texts[0], lines = type.wrap(phrase, to: maxWidth, balance: true)
                for smaller in texts.dropFirst() where lines.count > 2 {
                    type = smaller
                    lines = type.wrap(phrase, to: maxWidth, balance: true)
                }
                let step = type.size * 1.28
                let capacity = Int((size.height/2-61)/step)
                for offset in stride(from: 0, to: lines.count, by: capacity) {
                    if slot == 2 { end(); begin(); slot = 0 }
                    let rect = CGRect(x: 20,y: CGFloat(slot)*size.height/2+16,
                                      width: size.width-40,height: size.height/2-32)
                    ticket(rect, stub: 154, section: section)
                    motif(index + section, center: CGPoint(x: 97,y: rect.midY), scale: 1.5)
                    let slice = lines[offset..<min(offset+capacity,lines.count)]
                    let first = rect.midY - CGFloat(slice.count-1)*step/2
                    for (i,line) in slice.enumerated() {
                        text(line, type, x: textLeft, centerY: first + CGFloat(i)*step)
                    }
                    if slot == 0 {
                        c.saveGState()
                        c.setLineDash(phase: 0,lengths: [3,4])
                        stroke(CGPoint(x: 19,y: size.height/2),CGPoint(x: size.width-19,y: size.height/2),
                               Ink.color(155,161,160),0.55)
                        c.restoreGState()
                    }
                    slot += 1
                }
            }
        }
        end()
    }

    private func stroke(_ a: CGPoint, _ b: CGPoint, _ ink: CGColor, _ width: CGFloat) {
        c.setStrokeColor(ink); c.setLineWidth(width)
        c.beginPath(); c.move(to: a); c.addLine(to: b); c.strokePath()
    }

    private func ticket(_ rect: CGRect, stub: CGFloat, section: Int) {
        let accent = section.isMultiple(of: 2) ? Ink.pine : Ink.red
        let tint = section.isMultiple(of: 2) ? Ink.mint : Ink.pink
        let divider = rect.minX+stub, radius: CGFloat = stub > 100 ? 17 : 11
        let outline = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        c.saveGState()
        c.addPath(outline); c.clip()
        c.setFillColor(tint); c.fill(CGRect(x: rect.minX,y: rect.minY,width: stub,height: rect.height))
        for i in 0..<4 {
            let offset = CGFloat(i)*8
            stroke(CGPoint(x: rect.minX+offset,y: rect.minY-3),
                   CGPoint(x: rect.minX-3,y: rect.minY+offset),accent,2.7)
        }
        c.restoreGState()
        c.setStrokeColor(accent); c.setLineWidth(1.35); c.addPath(outline); c.strokePath()
        c.saveGState()
        c.setLineDash(phase: 0,lengths: [2.3,4])
        stroke(CGPoint(x: divider,y: rect.minY+6),CGPoint(x: divider,y: rect.maxY-6),accent,0.8)
        c.restoreGState()
        // Inward semicircular perforations leave a clean white edge on the ticket.
        let hole: CGFloat = stub > 100 ? 6 : 4
        for (y, top) in [(rect.minY,true),(rect.maxY,false)] {
            c.saveGState(); c.clip(to: rect.insetBy(dx: -2,dy: -0.8))
            let center = CGPoint(x: divider, y: y)
            c.setFillColor(Ink.white)
            c.fillEllipse(in: CGRect(x: divider-hole-0.5,y: y-hole-0.5,width: 2*hole+1,height: 2*hole+1))
            c.beginPath()
            c.addArc(center: center, radius: hole, startAngle: 0, endAngle: .pi, clockwise: !top)
            c.setStrokeColor(accent); c.setLineWidth(0.9); c.strokePath()
            c.restoreGState()
        }
    }

    // Small, original vector emblems also remain sharp when the cards are enlarged.
    private func motif(_ variant: Int, center: CGPoint, scale: CGFloat) {
        c.saveGState()
        c.translateBy(x: center.x,y: center.y); c.scaleBy(x: scale,y: scale)
        func oval(_ x: CGFloat,_ y: CGFloat,_ w: CGFloat,_ h: CGFloat,_ ink: CGColor) {
            c.setFillColor(ink); c.fillEllipse(in: CGRect(x: x,y: y,width: w,height: h))
        }
        func polygon(_ pts: [CGPoint],_ ink: CGColor) {
            c.beginPath(); c.addLines(between: pts); c.closePath(); c.setFillColor(ink); c.fillPath()
        }
        func star(_ x: CGFloat,_ y: CGFloat,_ r: CGFloat) {
            polygon((0..<8).map { i in
                let a = CGFloat(i) * .pi/4, d = i.isMultiple(of: 2) ? r : r*0.32
                return CGPoint(x: x+cos(a)*d,y: y+sin(a)*d)
            },Ink.gold)
        }
        func note(_ x: CGFloat,_ y: CGFloat,_ s: CGFloat,_ ink: CGColor) {
            c.saveGState(); c.translateBy(x: x,y: y); c.scaleBy(x: s,y: s)
            polygon([.init(x: 0,y: 0),.init(x: 0,y: -23),.init(x: 19,y: -27),
                     .init(x: 19,y: -3),.init(x: 16,y: -3),.init(x: 16,y: -20),
                     .init(x: 3,y: -17),.init(x: 3,y: 0)],ink)
            oval(-6,-3,9,6,ink); oval(10,-6,9,6,ink); c.restoreGState()
        }
        if variant.isMultiple(of: 2) {
            // A teal songbird with a contrasting folded wing and an open golden beak.
            polygon([.init(x: -19,y: 3),.init(x: -35,y: -4),.init(x: -28,y: 7),
                     .init(x: -33,y: 8),.init(x: -18,y: 15)],Ink.pine)
            oval(-26,-9,40,30,Ink.blue); oval(-5,-17,24,23,Ink.blue)
            oval(-19,1,23,13,Ink.pine); oval(10,-10,3.4,3.4,Ink.navy)
            polygon([.init(x: 18,y: -9),.init(x: 29,y: -8),.init(x: 18,y: -4)],Ink.gold)
            polygon([.init(x: 18,y: -3),.init(x: 25,y: -4),.init(x: 18,y: 0)],Ink.gold)
            stroke(.init(x: -12,y: 19),.init(x: -14,y: 24),Ink.navy,1.7)
            stroke(.init(x: -3,y: 19),.init(x: -5,y: 24),Ink.navy,1.7)
            note(22,-14,0.68,Ink.red); star(-29,-17,4.3)
        } else {
            note(-14,10,1.25,Ink.red); note(20,18,0.72,Ink.pine)
            star(-26,-16,5.4); star(30,-9,4.3)
            oval(-26,19,3,3,Ink.coral)
        }
        c.restoreGState()
    }
}

private struct SongCardPair {
    let original: String
    let reading: String
    /// Continuations of one phrase do not receive a new phrase divider.
    let startsPhrase: Bool
}

/// A line break is shared by both languages. Source spacing and punctuation inside
/// each displayed English line come directly from the document.
private struct PairedCardType {
    let original: CardType
    let reading: CardType
    let width: CGFloat

    init(english: CGFloat, kana: CGFloat, width: CGFloat) {
        original = CardType(english: english)
        reading = CardType(kana)
        self.width = width
    }

    func lines(_ words: [KanaCardWord]) -> [SongCardPair] {
        var result: [SongCardPair] = []
        var english = "", kana = ""
        func finish() {
            guard !english.isEmpty || !kana.isEmpty else { return }
            result.append(SongCardPair(original: english.trimmingCharacters(in: .whitespaces),
                                       reading: kana, startsPhrase: result.isEmpty))
            english = ""; kana = ""
        }
        for word in words {
            let nextEnglish = english + word.original
            let nextKana = kana.isEmpty ? word.reading : kana + " " + word.reading
            if original.width(nextEnglish.trimmingCharacters(in: .whitespaces)) <= width,
               reading.width(nextKana) <= width {
                english = nextEnglish; kana = nextKana
                continue
            }
            finish()
            let bare = word.original.trimmingCharacters(in: .whitespaces)
            if original.width(bare) <= width, reading.width(word.reading) <= width {
                english = word.original; kana = word.reading
                continue
            }
            // A single over-wide word owns all its continuation rows. Preserve its
            // graphemes and both complete texts without borrowing from the next word.
            let upper = fragments(bare, type: original)
            let lower = fragments(word.reading, type: reading)
            for index in 0..<max(upper.count,lower.count) {
                result.append(SongCardPair(original: index < upper.count ? upper[index] : "",
                                           reading: index < lower.count ? lower[index] : "",
                                           startsPhrase: result.isEmpty))
            }
        }
        finish()
        guard result.count == 2, words.count > 1 else { return result }
        // Two well-balanced pairs keep the end of a short lyric from stranding a
        // single word on the next line. Prefer the writer’s punctuation if it fits.
        func pair(_ slice: ArraySlice<KanaCardWord>, first: Bool) -> SongCardPair {
            SongCardPair(original: slice.map(\.original).joined().trimmingCharacters(in: .whitespaces),
                         reading: slice.map(\.reading).joined(separator: " "), startsPhrase: first)
        }
        var best = CGFloat.greatestFiniteMagnitude
        for split in 1..<words.count {
            let a = pair(words[..<split], first: true), b = pair(words[split...], first: false)
            let first = max(original.width(a.original), reading.width(a.reading))
            let second = max(original.width(b.original), reading.width(b.reading))
            guard max(first,second) <= width else { continue }
            let atPause = a.original.last.map { ",;:!?.".contains($0) } ?? false
            let penalty = abs(first-second) + (atPause ? 0 : width * 0.3)
            if penalty < best { result = [a,b]; best = penalty }
        }
        return result
    }

    func displayCards(_ words: [KanaCardWord]) -> [[SongCardPair]] {
        let complete = lines(words)
        guard complete.count > 2 else { return [complete] }
        var result: [[SongCardPair]] = []
        func addClause(_ clause: ArraySlice<KanaCardWord>, rows: [SongCardPair]) {
            if rows.count <= 2 {
                result.append(rows)
            } else if clause.count == 1 {
                // A single oversized word is the only case where a card has to
                // turn inside a word. Its continuation cards retain the same emblem.
                for offset in stride(from: 0,to: rows.count,by: 2) {
                    result.append(Array(rows[offset..<min(offset+2,rows.count)]))
                }
            } else {
                // Without a written pause, distribute words over cards instead of
                // letting the final word spill onto a card of its own.
                let cardCount = (rows.count+1)/2
                let leftCount = min(clause.count-1,max(1,clause.count*(cardCount/2)/cardCount))
                let left = clause.prefix(leftCount), right = clause.dropFirst(leftCount)
                addClause(left,rows: lines(Array(left)))
                addClause(right,rows: lines(Array(right)))
            }
        }
        var start = words.startIndex
        let closers = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "’”\"')]"))
        for (index,word) in words.enumerated() {
            let ending = word.original.trimmingCharacters(in: closers).last
            guard index == words.count-1 || ending.map({ ",.;:!?…".contains($0) }) == true else { continue }
            let clause = words[start...index]
            addClause(clause,rows: clause.count == words.count ? complete : lines(Array(clause)))
            start = index+1
        }
        return result
    }

    private func fragments(_ value: String, type: CardType) -> [String] {
        let string = value as NSString
        let setter = CTTypesetterCreateWithAttributedString(type.attributed(value))
        var lines: [String] = [], position = 0
        while position < string.length {
            let count = max(string.rangeOfComposedCharacterSequence(at: position).length,
                            CTTypesetterSuggestLineBreak(setter, position, Double(width)))
            lines.append(string.substring(with: NSRange(location: position,length: count)))
            position += count
        }
        return lines
    }
}

private extension CardPainter {
    func pairedText(_ pair: SongCardPair, type: PairedCardType, x: CGFloat, center: CGFloat, section: Int) {
        let gap = type.original.size * 0.18
        let height = type.original.size + gap + type.reading.size
        text(pair.original, type.original, x: x, centerY: center-height/2+type.original.size/2)
        text(pair.reading, type.reading, x: x, centerY: center+height/2-type.reading.size/2,
             color: section.isMultiple(of: 2) ? Ink.pine : Ink.red)
    }

    func bilingualHandout(_ sheet: KanaCardSheet) {
        let x: CGFloat = 89, bottom = size.height-25, step: CGFloat = 57, inset: CGFloat = 12
        let type = PairedCardType(english: 24, kana: 20, width: size.width-x-40)
        let header = CardType(32)
        let titles = header.wrap([sheet.title], to: size.width-145)
        let normalTop: CGFloat = titles.count == 1 ? 85 : 24
        var y: CGFloat = 24
        func start() {
            begin(); y = normalTop
            if titles.count == 1 {
                text(titles[0], header, x: 34, centerY: 49, color: Ink.red)
                motif(0, center: CGPoint(x: size.width-66,y: 47), scale: 0.8)
            }
        }
        start()
        if titles.count > 1 {
            motif(0, center: CGPoint(x: size.width-66,y: 47), scale: 0.8)
            for title in titles {
                if y+43 > bottom { end(); start() }
                text(title, header, x: 34, centerY: y+20, color: Ink.red)
                y += 43
            }
            y += 12
        }
        let sections = sheet.sections.map { $0.bilingualPhrases.flatMap(type.lines) }
        for (section, rows) in sections.enumerated() {
            var startRow = 0
            while startRow < rows.count {
                let remaining = rows.count-startRow
                let fullCapacity = Int((bottom-normalTop-2*inset)/step)
                var available = Int((bottom-y-2*inset)/step)
                if y > normalTop, available < remaining, available < 3 || remaining <= fullCapacity {
                    end(); start(); available = fullCapacity
                }
                var count = min(remaining,available)
                if count < remaining {
                    // Keep a multi-line phrase together if the current page can end
                    // at an earlier phrase boundary without producing a tiny fragment.
                    count = min(count,max(1,remaining-2))
                    if let boundary = (startRow+1...startRow+count).last(where: { rows[$0].startsPhrase }),
                       boundary-startRow >= 3 { count = boundary-startRow }
                }
                // When the next section needs a fresh sheet, use the spare space
                // for a little more breathing room between children’s reading lines.
                let headroom = bottom-y-2*inset
                let nextCount = section+1 < sections.count ? sections[section+1].count : 0
                let canShare = nextCount > 0 && count == remaining
                    && 2*inset+12+CGFloat(count+nextCount)*step <= headroom
                let spacing = canShare ? step : min(78,headroom/CGFloat(count))
                let height = 2*inset+CGFloat(count)*spacing
                let rect = CGRect(x: 24,y: y,width: size.width-48,height: height)
                ticket(rect,stub: 50,section: section)
                motif(section,center: CGPoint(x: 49,y: rect.midY),scale: 0.49)
                for index in 0..<count {
                    let row = rows[startRow+index]
                    let top = rect.minY+inset+CGFloat(index)*spacing
                    if index > 0, row.startsPhrase {
                        stroke(CGPoint(x: x,y: top),CGPoint(x: rect.maxX-16,y: top),
                               section.isMultiple(of: 2) ? Ink.mint : Ink.pink,1.0)
                    }
                    pairedText(row,type: type,x: x,center: top+spacing/2,section: section)
                }
                y += height+12; startRow += count
                if startRow < rows.count { end(); start() }
            }
        }
        end()
    }

    func bilingualDisplay(_ sheet: KanaCardSheet) {
        let x: CGFloat = 156
        let type = PairedCardType(english: 43,kana: 32,width: size.width-x-40)
        var slot = 0
        begin()
        for (section,part) in sheet.sections.enumerated() {
            for (phraseIndex,phrase) in part.bilingualPhrases.enumerated() {
                for card in type.displayCards(phrase) {
                    if slot == 2 { end(); begin(); slot = 0 }
                    let rect = CGRect(x: 20,y: CGFloat(slot)*size.height/2+16,
                                      width: size.width-40,height: size.height/2-32)
                    ticket(rect,stub: 112,section: section)
                    motif(section+phraseIndex,center: CGPoint(x: 76,y: rect.midY),scale: 1.16)
                    for (index,pair) in card.enumerated() {
                        let center = rect.midY+(CGFloat(index)-CGFloat(card.count-1)/2)*112
                        pairedText(pair,type: type,x: x,center: center,section: section)
                    }
                    if slot == 0 {
                        c.saveGState(); c.setLineDash(phase: 0,lengths: [3,4])
                        stroke(CGPoint(x: 19,y: size.height/2),CGPoint(x: size.width-19,y: size.height/2),
                               Ink.color(155,161,160),0.55)
                        c.restoreGState()
                    }
                    slot += 1
                }
            }
        }
        end()
    }
}
