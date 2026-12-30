import Foundation
import PDFKit

/// Native, zero-external-dependency macOS reader for Office documents (`.xlsx`, `.docx`, `.pptx`),
/// `.pdf`, and `.rtf`/`.doc`/`.odt` files so `fs_read` and the Code Workshop preview can inspect
/// real spreadsheets (including embedded hyperlinks like YouTube URLs) and documents out of the box.
public enum OfficeDocumentReader {
    public static let supportedExtensions: Set<String> = [
        "xlsx", "docx", "pptx", "pdf", "rtf", "doc", "odt"
    ]

    public static func extractText(from url: URL) -> String? {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "xlsx":
            return extractXLSX(from: url)
        case "docx":
            return extractDOCX(from: url) ?? extractViaTextUtil(from: url)
        case "pptx":
            return extractPPTX(from: url)
        case "pdf":
            return extractPDF(from: url)
        case "rtf", "doc", "odt":
            return extractViaTextUtil(from: url)
        default:
            return nil
        }
    }

    // MARK: - XLSX (OpenXML Spreadsheet + Shared Strings + Hyperlinks)

    private static func extractXLSX(from url: URL) -> String? {
        let entries = listZipEntries(at: url)
        guard !entries.isEmpty else { return nil }

        let sharedStrings: [String]
        if let ssData = readZipEntry("xl/sharedStrings.xml", at: url) {
            sharedStrings = XLSXSharedStringsParser.parse(data: ssData)
        } else {
            sharedStrings = []
        }

        // Map sheet names from xl/workbook.xml + xl/_rels/workbook.xml.rels
        let workbookRels: [String: String] = readZipEntry("xl/_rels/workbook.xml.rels", at: url)
            .map { OpenXMLRelsParser.parse(data: $0) } ?? [:]
        var orderedSheets: [(name: String, path: String)] = []
        if let wbData = readZipEntry("xl/workbook.xml", at: url) {
            let parsed = XLSXWorkbookParser.parse(data: wbData)
            for item in parsed {
                if let target = workbookRels[item.relID] {
                    let cleanTarget = target.hasPrefix("/") ? String(target.dropFirst()) : (target.hasPrefix("xl/") ? target : "xl/\(target)")
                    orderedSheets.append((item.name, cleanTarget))
                }
            }
        }
        if orderedSheets.isEmpty {
            let sheetEntries = entries
                .filter { $0.hasPrefix("xl/worksheets/sheet") && $0.hasSuffix(".xml") }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            orderedSheets = sheetEntries.enumerated().map { ("Hoja \($0.offset + 1)", $0.element) }
        }
        guard !orderedSheets.isEmpty else { return nil }

        var sections: [String] = []
        for sheet in orderedSheets {
            guard let sheetData = readZipEntry(sheet.path, at: url) else { continue }
            let sheetFileName = (sheet.path as NSString).lastPathComponent
            let relsPath = "xl/worksheets/_rels/\(sheetFileName).rels"
            let sheetRels = readZipEntry(relsPath, at: url)
                .map { OpenXMLRelsParser.parse(data: $0) } ?? [:]

            let parsedSheet = XLSXSheetParser.parse(
                data: sheetData,
                sharedStrings: sharedStrings,
                hyperlinksByRelID: sheetRels
            )
            var sheetLines: [String] = ["## Hoja: \(sheet.name)"]
            if parsedSheet.rows.isEmpty {
                sheetLines.append("(hoja vacía)")
            } else {
                for row in parsedSheet.rows {
                    sheetLines.append(row.joined(separator: " | "))
                }
            }
            if !parsedSheet.extraLinks.isEmpty {
                sheetLines.append("")
                sheetLines.append("Enlaces detectados en la hoja:")
                for link in parsedSheet.extraLinks {
                    sheetLines.append("- \(link)")
                }
            }
            sections.append(sheetLines.joined(separator: "\n"))
        }

        let result = sections.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }

    // MARK: - DOCX (OpenXML Word + Hyperlinks)

    private static func extractDOCX(from url: URL) -> String? {
        guard let docData = readZipEntry("word/document.xml", at: url) else { return nil }
        let rels = readZipEntry("word/_rels/document.xml.rels", at: url)
            .map { OpenXMLRelsParser.parse(data: $0) } ?? [:]
        let text = DOCXDocumentParser.parse(data: docData, rels: rels)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    // MARK: - PPTX (OpenXML Slides)

    private static func extractPPTX(from url: URL) -> String? {
        let slides = listZipEntries(at: url)
            .filter { $0.hasPrefix("ppt/slides/slide") && $0.hasSuffix(".xml") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        guard !slides.isEmpty else { return nil }
        var sections: [String] = []
        for (idx, path) in slides.enumerated() {
            guard let data = readZipEntry(path, at: url) else { continue }
            let text = SimpleXMLTextExtractor.parse(data: data, textTag: "a:t", lineBreakTag: "a:p")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                sections.append("## Diapositiva \(idx + 1)\n\(text)")
            }
        }
        return sections.isEmpty ? nil : sections.joined(separator: "\n\n")
    }

    // MARK: - PDF (PDFKit)

    private static func extractPDF(from url: URL) -> String? {
        guard let doc = PDFDocument(url: url), doc.pageCount > 0 else { return nil }
        var pages: [String] = []
        let limit = min(doc.pageCount, 80)
        for i in 0..<limit {
            if let text = doc.page(at: i)?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                pages.append("--- Página \(i + 1) ---\n\(text)")
            }
        }
        if doc.pageCount > limit {
            pages.append("[…\(doc.pageCount - limit) páginas adicionales omitidas]")
        }
        return pages.isEmpty ? nil : pages.joined(separator: "\n\n")
    }

    // MARK: - macOS textutil & unzip helpers

    private static func extractViaTextUtil(from url: URL) -> String? {
        guard let data = runQuickProcess("/usr/bin/textutil", arguments: ["-convert", "txt", "-stdout", url.path]) else {
            return nil
        }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private static func listZipEntries(at url: URL) -> [String] {
        guard let data = runQuickProcess("/usr/bin/unzip", arguments: ["-Z1", url.path]) else { return [] }
        return String(decoding: data, as: UTF8.self)
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func readZipEntry(_ entry: String, at url: URL) -> Data? {
        runQuickProcess("/usr/bin/unzip", arguments: ["-p", url.path, entry])
    }

    private static func runQuickProcess(_ executable: String, arguments: [String]) -> Data? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        do {
            try proc.run()
        } catch {
            return nil
        }
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 || !data.isEmpty else { return nil }
        return data
    }
}

// MARK: - Lightweight XML Parsers

private final class OpenXMLRelsParser: NSObject, XMLParserDelegate {
    private var rels: [String: String] = [:]

    static func parse(data: Data) -> [String: String] {
        let delegate = OpenXMLRelsParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.rels
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String] = [:]) {
        if elementName == "Relationship",
           let id = attributes["Id"],
           let target = attributes["Target"] {
            rels[id] = target
        }
    }
}

private final class XLSXSharedStringsParser: NSObject, XMLParserDelegate {
    private var strings: [String] = []
    private var insideSI = false
    private var insideT = false
    private var current = ""

    static func parse(data: Data) -> [String] {
        let delegate = XLSXSharedStringsParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.strings
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String] = [:]) {
        if elementName == "si" {
            insideSI = true
            current = ""
        } else if insideSI && elementName == "t" {
            insideT = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if insideT { current += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "t" {
            insideT = false
        } else if elementName == "si" {
            insideSI = false
            strings.append(current)
        }
    }
}

private final class XLSXWorkbookParser: NSObject, XMLParserDelegate {
    private var sheets: [(name: String, relID: String)] = []

    static func parse(data: Data) -> [(name: String, relID: String)] {
        let delegate = XLSXWorkbookParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.sheets
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String] = [:]) {
        if elementName == "sheet", let name = attributes["name"] {
            let relID = attributes["r:id"] ?? attributes["id"] ?? ""
            if !relID.isEmpty {
                sheets.append((name, relID))
            }
        }
    }
}

private final class XLSXSheetParser: NSObject, XMLParserDelegate {
    private let sharedStrings: [String]
    private let hyperlinksByRelID: [String: String]

    private var rawRows: [[(colIndex: Int, ref: String, value: String)]] = []
    private var currentRow: [(colIndex: Int, ref: String, value: String)] = []
    private var cellRef = ""
    private var cellType = ""
    private var insideV = false
    private var insideT = false
    private var cellBuffer = ""
    private var hyperlinksByCellRef: [String: String] = [:]

    init(sharedStrings: [String], hyperlinksByRelID: [String: String]) {
        self.sharedStrings = sharedStrings
        self.hyperlinksByRelID = hyperlinksByRelID
    }

    static func parse(
        data: Data,
        sharedStrings: [String],
        hyperlinksByRelID: [String: String]
    ) -> (rows: [[String]], extraLinks: [String]) {
        let delegate = XLSXSheetParser(sharedStrings: sharedStrings, hyperlinksByRelID: hyperlinksByRelID)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()

        var attachedLinks: Set<String> = []
        var formattedRows: [[String]] = []
        for row in delegate.rawRows {
            guard !row.isEmpty else { continue }
            let maxCol = min(40, row.map(\.colIndex).max() ?? 0)
            var cols = Array(repeating: "", count: maxCol + 1)
            for cell in row where cell.colIndex <= maxCol {
                var val = cell.value.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                if let url = delegate.hyperlinksByCellRef[cell.ref], !url.isEmpty {
                    attachedLinks.insert(url)
                    if !val.contains(url) {
                        val = val.isEmpty ? url : "\(val) (\(url))"
                    }
                }
                cols[cell.colIndex] = val
            }
            while cols.last == "" { cols.removeLast() }
            if !cols.isEmpty {
                formattedRows.append(cols)
            }
        }

        let allExternalLinks = hyperlinksByRelID.values
            .filter { $0.hasPrefix("http://") || $0.hasPrefix("https://") }
        let extra = Array(Set(allExternalLinks).subtracting(attachedLinks)).sorted()
        return (formattedRows, extra)
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String] = [:]) {
        switch elementName {
        case "row":
            currentRow = []
        case "c":
            cellRef = attributes["r"] ?? ""
            cellType = attributes["t"] ?? ""
            cellBuffer = ""
        case "v":
            insideV = true
            cellBuffer = ""
        case "t":
            if cellType == "inlineStr" {
                insideT = true
            }
        case "hyperlink":
            if let ref = attributes["ref"] {
                let relID = attributes["r:id"] ?? attributes["id"] ?? ""
                if let target = hyperlinksByRelID[relID] {
                    hyperlinksByCellRef[ref] = target
                } else if let loc = attributes["location"], !loc.isEmpty {
                    hyperlinksByCellRef[ref] = loc
                }
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if insideV || insideT {
            cellBuffer += string
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        switch elementName {
        case "v":
            insideV = false
        case "t":
            insideT = false
        case "c":
            let resolvedValue: String
            if cellType == "s", let idx = Int(cellBuffer.trimmingCharacters(in: .whitespacesAndNewlines)),
               idx >= 0 && idx < sharedStrings.count {
                resolvedValue = sharedStrings[idx]
            } else if cellType == "b" {
                resolvedValue = cellBuffer == "1" ? "TRUE" : "FALSE"
            } else {
                resolvedValue = cellBuffer
            }
            let colIdx = Self.columnIndex(from: cellRef) ?? currentRow.count
            if !resolvedValue.isEmpty || hyperlinksByCellRef[cellRef] != nil {
                currentRow.append((colIdx, cellRef, resolvedValue))
            }
        case "row":
            if !currentRow.isEmpty {
                rawRows.append(currentRow)
            }
        default:
            break
        }
    }

    private static func columnIndex(from ref: String) -> Int? {
        var result = 0
        var sawLetter = false
        for scalar in ref.unicodeScalars {
            if scalar.value >= 65 && scalar.value <= 90 {
                sawLetter = true
                result = result * 26 + Int(scalar.value - 64)
            } else if scalar.value >= 97 && scalar.value <= 122 {
                sawLetter = true
                result = result * 26 + Int(scalar.value - 96)
            } else {
                break
            }
        }
        return sawLetter ? max(0, result - 1) : nil
    }
}

private final class DOCXDocumentParser: NSObject, XMLParserDelegate {
    private let rels: [String: String]
    private var paragraphs: [String] = []
    private var currentParagraph = ""
    private var insideT = false
    private var activeHyperlinkURL: String?

    init(rels: [String: String]) {
        self.rels = rels
    }

    static func parse(data: Data, rels: [String: String]) -> String {
        let delegate = DOCXDocumentParser(rels: rels)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.paragraphs.joined(separator: "\n")
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String] = [:]) {
        switch elementName {
        case "w:p":
            currentParagraph = ""
        case "w:t":
            insideT = true
        case "w:tab":
            currentParagraph += "\t"
        case "w:br":
            currentParagraph += "\n"
        case "w:hyperlink":
            let relID = attributes["r:id"] ?? attributes["id"] ?? ""
            activeHyperlinkURL = rels[relID]
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if insideT {
            currentParagraph += string
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        switch elementName {
        case "w:t":
            insideT = false
        case "w:hyperlink":
            if let url = activeHyperlinkURL, !url.isEmpty, !currentParagraph.contains(url) {
                currentParagraph += " (\(url))"
            }
            activeHyperlinkURL = nil
        case "w:p":
            let trimmed = currentParagraph.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                paragraphs.append(trimmed)
            }
        default:
            break
        }
    }
}

private final class SimpleXMLTextExtractor: NSObject, XMLParserDelegate {
    private let textTag: String
    private let lineBreakTag: String
    private var lines: [String] = []
    private var currentLine = ""
    private var insideText = false

    init(textTag: String, lineBreakTag: String) {
        self.textTag = textTag
        self.lineBreakTag = lineBreakTag
    }

    static func parse(data: Data, textTag: String, lineBreakTag: String) -> String {
        let delegate = SimpleXMLTextExtractor(textTag: textTag, lineBreakTag: lineBreakTag)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.lines.joined(separator: "\n")
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String] = [:]) {
        if elementName == lineBreakTag {
            currentLine = ""
        } else if elementName == textTag {
            insideText = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if insideText { currentLine += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == textTag {
            insideText = false
        } else if elementName == lineBreakTag {
            let trimmed = currentLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { lines.append(trimmed) }
        }
    }
}
