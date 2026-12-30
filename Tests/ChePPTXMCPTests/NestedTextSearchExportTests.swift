import Testing
import Foundation
import CheMCPKit
import PPTXSwift
@testable import ChePPTXMCP

/// PsychQuant/che-pptx-mcp#13：`search_text` 與 `export_markdown` 原本只看投影片
/// 頂層的 `.shape`。群組（`.group`，可以巢狀）裡的形狀文字搜不到也不匯出；投影片
/// 上有未建模元素（`.raw`，例如 `mc:AlternateContent` 包的方程式形狀）時，
/// `search_text` 回「No matches found」會被讀成「投影片上沒有這段文字」。
///
/// 這個檔案鎖定三件事：
///
/// 1. 只有頂層形狀的投影片，兩個工具的輸出一個字都不變。
/// 2. 群組內（含巢狀群組）的文字依文件順序被搜尋與匯出，搜尋結果指名所屬群組。
/// 3. 有 `.raw` 元素的投影片，兩個工具都註明「有 N 個未建模元素，其中文字未搜尋／
///    未匯出」。
/// 4. `search_text` 也搜尋表格儲存格（頂層與群組內），結果指名列與欄。
///
/// 連接線（`.connector`）：pptx-swift 0.6.0 的 `Connector` 沒有文字欄位（ECMA-376
/// 的 `CT_Connector` 也沒有 `txBody`），所以沒有「連接線上的文字」可以搜尋；這裡
/// 只確認連接線不會中斷走訪、不會產生多餘的結果。
@MainActor struct NestedTextSearchExportTests {
    let server: PPTXMCPServer

    init() async throws {
        server = await PPTXMCPServer()
    }

    func call(_ tool: String, _ args: [String: Value]) throws -> String {
        try server.executeToolTask(name: tool, args: args)
    }

    func install(_ docId: String, _ slides: [Slide]) {
        var pres = PptxWriter.createNew()
        pres.slides = slides
        server.initializeSession(docId: docId, presentation: pres, sourcePath: nil, autosave: false)
    }

    // MARK: - Fixture

    static func textShape(_ id: Int, _ name: String, _ text: String, placeholder: PlaceholderType? = nil) -> SlideElement {
        .shape(Shape(id: id, name: name, placeholder: placeholder,
                     textBody: TextBody(paragraphs: [TextParagraph(text: text)])))
    }

    static func table(_ id: Int, _ name: String, _ rows: [[String]]) -> SlideElement {
        .graphicFrame(GraphicFrame(id: id, name: name, table: DrawingTable(
            columns: rows.first?.map { _ in TableColumn(width: 914400) } ?? [],
            rows: rows.map { TableRow(height: 370840, cells: $0.map { TableCell(text: $0) }) })))
    }

    static func raw(ids: [Int]) -> SlideElement {
        .raw(RawSlideElement(
            localName: "AlternateContent",
            xml: "<mc:AlternateContent xmlns:mc=\"http://schemas.openxmlformats.org/markup-compatibility/2006\"><mc:Fallback/></mc:AlternateContent>",
            elementIds: ids))
    }

    /// 頂層形狀（id 2）＋群組 10［形狀 11、連接線 12、巢狀群組 20［形狀 21］］＋頂層形狀 3。
    static let nestedSlide = Slide(elements: [
        textShape(2, "Title 1", "Roadmap overview", placeholder: .title),
        .group(GroupShape(id: 10, name: "Group 9", elements: [
            textShape(11, "TextBox 10", "Alpha milestone"),
            .connector(Connector(id: 12, name: "Straight Arrow Connector 11",
                                  startConnection: ConnectionSite(shapeId: 11, index: 0))),
            .group(GroupShape(id: 20, name: "Group 19", elements: [
                textShape(21, "TextBox 20", "Beta milestone"),
            ])),
        ])),
        textShape(3, "TextBox 2", "Closing remark"),
    ])

    // MARK: - Scenario: 只有頂層形狀的投影片，輸出不變

    @Test func `search_text keeps its exact output for top-level shapes`() throws {
        install("flat-search", [
            Slide(elements: [Self.textShape(2, "Title 1", "Quarterly plan", placeholder: .title)]),
            Slide(elements: [Self.textShape(5, "TextBox 4", "The PLAN in detail")]),
        ])
        let hits = try call("search_text", ["doc_id": .string("flat-search"), "query": .string("plan")])
        #expect(hits == """
        Slide 0, Shape id=2 "Title 1": "Quarterly plan"
        Slide 1, Shape id=5 "TextBox 4": "The PLAN in detail"
        """)

        let none = try call("search_text", ["doc_id": .string("flat-search"), "query": .string("absent")])
        #expect(none == "No matches found")
    }

    @Test func `export_markdown keeps its exact output for top-level shapes, tables and notes`() throws {
        install("flat-export", [
            Slide(elements: [
                Self.textShape(2, "Title 1", "Quarterly plan", placeholder: .title),
                Self.textShape(3, "Subtitle 2", "FY27", placeholder: .subtitle),
                Self.table(4, "Table 3", [["Item", "Owner"], ["Budget", "Ann"]]),
                Self.textShape(5, "TextBox 4", "Body text"),
            ], notes: "Speak slowly"),
            Slide(elements: [Self.textShape(2, "Title 1", "Second", placeholder: .centerTitle)]),
        ])
        let md = try call("export_markdown", ["doc_id": .string("flat-export")])
        #expect(md == "# Quarterly plan\n\n## FY27\n\nBody text\n\n"
            + "| Item | Owner |\n| --- | --- |\n| Budget | Ann |\n\n"
            + "> **Notes:** Speak slowly\n\n"
            + "\n---\n\n# Second\n\n")
    }

    // MARK: - Scenario: search_text 走訪群組

    @Test func `search_text finds text in a group and names the group`() throws {
        install("group-search", [Slide(), Self.nestedSlide])
        let hits = try call("search_text", ["doc_id": .string("group-search"), "query": .string("alpha")])
        #expect(hits == "Slide 1, Shape id=11 \"TextBox 10\" (in Group id=10 \"Group 9\"): \"Alpha milestone\"")
    }

    @Test func `search_text finds text in a nested group and lists the groups outermost first`() throws {
        install("nested-search", [Self.nestedSlide])
        let hits = try call("search_text", ["doc_id": .string("nested-search"), "query": .string("beta")])
        #expect(hits == "Slide 0, Shape id=21 \"TextBox 20\" (in Group id=10 \"Group 9\" > Group id=20 \"Group 19\"): \"Beta milestone\"")
    }

    @Test func `search_text lists top-level and grouped matches in document order`() throws {
        install("order-search", [Self.nestedSlide])
        let hits = try call("search_text", ["doc_id": .string("order-search"), "query": .string("e")])
        let ids = hits.split(separator: "\n").map { line in
            line.split(separator: " ").first { $0.hasPrefix("id=") }.map(String.init) ?? ""
        }
        #expect(ids == ["id=2", "id=11", "id=21", "id=3"], "\(hits)")
    }

    // MARK: - Scenario: search_text 搜尋表格儲存格

    /// 表格是模型裡另一種帶文字的元素（`TableCell.textBody`）；`export_markdown` 一直
    /// 有匯出，`search_text` 卻不搜尋，「找不到」同樣是錯誤的否定。
    @Test func `search_text finds text in a table cell and names the cell`() throws {
        install("table-search", [Slide(elements: [
            Self.textShape(2, "Title 1", "Budget review", placeholder: .title),
            Self.table(4, "Table 3", [["Item", "Owner"], ["Budget", "Ann"]]),
            Self.textShape(5, "TextBox 4", "No money here"),
        ])])
        let hits = try call("search_text", ["doc_id": .string("table-search"), "query": .string("budget")])
        #expect(hits == """
        Slide 0, Shape id=2 "Title 1": "Budget review"
        Slide 0, GraphicFrame id=4 "Table 3" row=1 col=0: "Budget"
        """)

        // 回報的 row／col 可以直接交給 update_cell。
        _ = try call("update_cell", [
            "doc_id": .string("table-search"), "slide_index": .int(0), "shape_id": .int(4),
            "row": .int(1), "col": .int(0), "text": .string("Spend"),
        ])
        let after = try call("search_text", ["doc_id": .string("table-search"), "query": .string("spend")])
        #expect(after == "Slide 0, GraphicFrame id=4 \"Table 3\" row=1 col=0: \"Spend\"")
    }

    @Test func `search_text finds text in a table that sits inside a group`() throws {
        install("group-table-search", [Slide(elements: [
            .group(GroupShape(id: 10, name: "Group 9", elements: [
                Self.table(11, "Table 10", [["Item", "Cost"], ["Rent", "100"]]),
            ])),
        ])])
        let hits = try call("search_text", ["doc_id": .string("group-table-search"), "query": .string("rent")])
        #expect(hits == "Slide 0, GraphicFrame id=11 \"Table 10\" row=1 col=0 (in Group id=10 \"Group 9\"): \"Rent\"")
    }

    // MARK: - Scenario: 連接線

    /// `Connector` 沒有文字欄位：連接線本身不產生結果，也不得讓它後面的同層元素
    /// （這裡是巢狀群組）被略過。
    @Test func `A connector neither produces a match nor hides the elements after it`() throws {
        install("connector", [Slide(elements: [
            .connector(Connector(id: 30, name: "Milestone connector")),
            Self.textShape(31, "TextBox 30", "After the connector"),
        ]), Self.nestedSlide])

        let byName = try call("search_text", ["doc_id": .string("connector"), "query": .string("connector 11")])
        #expect(byName == "No matches found", "names are not searched, for connectors as for shapes: \(byName)")

        let after = try call("search_text", ["doc_id": .string("connector"), "query": .string("milestone")])
        #expect(after.contains("Shape id=11"), "\(after)")
        #expect(after.contains("Shape id=21"), "the nested group after the connector is still walked: \(after)")
        #expect(!after.contains("id=30") && !after.contains("id=12"), "a connector carries no text: \(after)")

        let md = try call("export_markdown", ["doc_id": .string("connector")])
        #expect(md.hasPrefix("After the connector\n\n"), "\(md)")
        #expect(!md.contains("connector 11") && !md.contains("Milestone connector"), "\(md)")
    }

    // MARK: - Scenario: search_text 註明未建模元素

    @Test func `search_text says which slides hold raw elements when nothing matches`() throws {
        install("raw-miss", [
            Slide(elements: [Self.textShape(2, "Title 1", "Visible text")]),
            Slide(elements: [Self.raw(ids: [7]), Self.textShape(3, "TextBox 2", "Other"), Self.raw(ids: [8, 9])]),
        ])
        let text = try call("search_text", ["doc_id": .string("raw-miss"), "query": .string("equation")])
        let lines = text.split(separator: "\n").map(String.init)
        #expect(lines.first == "No matches found")
        #expect(lines.count == 2, "one note per slide that has raw elements: \(text)")
        #expect(lines.last?.contains("Slide 1") == true, "the note names the slide: \(text)")
        #expect(lines.last?.contains("2 個未建模元素") == true, "the note counts elements, not ids: \(text)")
        #expect(lines.last?.contains("id=7,8,9") == true, "the note lists the ids the raw elements carry: \(text)")
        #expect(lines.last?.contains("其中文字未搜尋") == true, "\(text)")
    }

    @Test func `search_text adds the raw-element note after the matches it did find`() throws {
        install("raw-hit", [
            Slide(elements: [Self.textShape(2, "Title 1", "Energy equation"), Self.raw(ids: [7])]),
        ])
        let text = try call("search_text", ["doc_id": .string("raw-hit"), "query": .string("equation")])
        let lines = text.split(separator: "\n").map(String.init)
        #expect(lines.first == "Slide 0, Shape id=2 \"Title 1\": \"Energy equation\"")
        #expect(lines.count == 2, "\(text)")
        #expect(lines.last?.contains("Slide 0") == true && lines.last?.contains("1 個未建模元素") == true, "\(text)")
        #expect(!text.contains("No matches found"), "\(text)")
    }

    @Test func `search_text counts raw elements inside groups and tolerates ones without an id`() throws {
        install("raw-group", [Slide(elements: [
            .group(GroupShape(id: 10, name: "Group 9", elements: [
                Self.raw(ids: []),
                .group(GroupShape(id: 20, name: "Group 19", elements: [Self.raw(ids: [])])),
            ])),
        ])])
        let text = try call("search_text", ["doc_id": .string("raw-group"), "query": .string("anything")])
        #expect(text.contains("2 個未建模元素"), "\(text)")
        #expect(!text.contains("id="), "no ids to list: \(text)")
    }

    // MARK: - Scenario: export_markdown 走訪群組

    @Test func `export_markdown writes grouped text in document order`() throws {
        install("group-export", [Self.nestedSlide])
        let md = try call("export_markdown", ["doc_id": .string("group-export")])
        #expect(md == "# Roadmap overview\n\nAlpha milestone\n\nBeta milestone\n\nClosing remark\n\n")
    }

    @Test func `export_markdown writes a table that sits inside a group`() throws {
        install("group-table", [Slide(elements: [
            Self.textShape(2, "Title 1", "Costs", placeholder: .title),
            .group(GroupShape(id: 10, name: "Group 9", elements: [
                Self.table(11, "Table 10", [["Item", "Cost"], ["Rent", "100"]]),
                Self.textShape(12, "TextBox 11", "Caption"),
            ])),
        ])])
        let md = try call("export_markdown", ["doc_id": .string("group-table")])
        #expect(md == "# Costs\n\nCaption\n\n| Item | Cost |\n| --- | --- |\n| Rent | 100 |\n\n")
    }

    // MARK: - Scenario: export_markdown 註明未建模元素

    @Test func `export_markdown notes the raw elements of each slide that has them`() throws {
        install("raw-export", [
            Slide(elements: [Self.textShape(2, "Title 1", "Plain", placeholder: .title)]),
            Slide(elements: [
                Self.textShape(2, "Title 1", "Formulas", placeholder: .title),
                Self.raw(ids: [7]),
                .group(GroupShape(id: 10, name: "Group 9", elements: [Self.raw(ids: [11])])),
            ], notes: "Derive on the board"),
        ])
        let md = try call("export_markdown", ["doc_id": .string("raw-export")])
        let slides = md.components(separatedBy: "\n---\n\n")
        #expect(slides.count == 2)
        #expect(slides[0] == "# Plain\n\n", "a slide without raw elements carries no note: \(slides[0])")
        #expect(slides[1] == "# Formulas\n\n"
            + "> **注意：** 此投影片有 2 個未建模元素（id=7,11），其中文字未匯出\n\n"
            + "> **Notes:** Derive on the board\n\n", "\(slides[1])")
    }

    // MARK: - Scenario: 真實檔案（讀檔路徑）

    static func shapeXML(id: Int, name: String, text: String) -> String {
        "<p:sp><p:nvSpPr><p:cNvPr id=\"\(id)\" name=\"\(name)\"/><p:cNvSpPr txBox=\"1\"/><p:nvPr/></p:nvSpPr>"
            + "<p:spPr><a:xfrm><a:off x=\"914400\" y=\"914400\"/><a:ext cx=\"1828800\" cy=\"914400\"/></a:xfrm>"
            + "<a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></p:spPr>"
            + "<p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:r><a:rPr lang=\"en-US\"/><a:t>\(text)</a:t></a:r></a:p></p:txBody></p:sp>"
    }

    static func groupXML(id: Int, name: String, children: String) -> String {
        "<p:grpSp><p:nvGrpSpPr><p:cNvPr id=\"\(id)\" name=\"\(name)\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>"
            + "<p:grpSpPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"3657600\" cy=\"1828800\"/>"
            + "<a:chOff x=\"0\" y=\"0\"/><a:chExt cx=\"3657600\" cy=\"1828800\"/></a:xfrm></p:grpSpPr>"
            + children + "</p:grpSp>"
    }

    /// 一份真實的 .pptx：pptx-swift 寫出空白簡報，再把群組（內含巢狀群組）與
    /// `mc:AlternateContent` 接進 `p:spTree` 結尾（不從別的 repo 複製二進位 fixture）。
    static func deckWithGroupAndAlternateContent() throws -> URL {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("pptx-nested-\(UUID().uuidString)")
        let unpacked = work.appendingPathComponent("unpacked")
        try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
        let source = work.appendingPathComponent("source.pptx")
        var pres = PptxWriter.createNew()
        pres.slides[0].elements = [textShape(2, "Title 1", "Top level text", placeholder: .title)]
        try PptxWriter.write(pres, to: source)
        try UnsupportedMediaSessionTests.run("/usr/bin/unzip", ["-q", source.path, "-d", unpacked.path])

        let injected = groupXML(id: 10, name: "Group 9", children:
            shapeXML(id: 11, name: "TextBox 10", text: "Grouped text")
                + groupXML(id: 20, name: "Group 19", children: shapeXML(id: 21, name: "TextBox 20", text: "Deeply grouped text")))
            + "<mc:AlternateContent xmlns:mc=\"http://schemas.openxmlformats.org/markup-compatibility/2006\">"
            + "<mc:Choice xmlns:a14=\"http://schemas.microsoft.com/office/drawing/2010/main\" Requires=\"a14\">"
            + shapeXML(id: 30, name: "TextBox 29", text: "Hidden in AlternateContent")
            + "</mc:Choice><mc:Fallback>" + shapeXML(id: 30, name: "TextBox 29", text: "Hidden in AlternateContent")
            + "</mc:Fallback></mc:AlternateContent>"

        let slide = unpacked.appendingPathComponent("ppt/slides/slide1.xml")
        let xml = try String(contentsOf: slide, encoding: .utf8)
        guard let range = xml.range(of: "</p:spTree>") else { throw CocoaError(.fileReadCorruptFile) }
        try xml.replacingCharacters(in: range, with: injected + "</p:spTree>").write(to: slide, atomically: true, encoding: .utf8)

        let deck = work.appendingPathComponent("deck.pptx")
        try UnsupportedMediaSessionTests.run("/usr/bin/zip", ["-q", "-r", "-X", deck.path, "."], in: unpacked)
        return deck
    }

    @Test func `A real file's grouped text is found and exported, and its AlternateContent is flagged`() throws {
        let deck = try Self.deckWithGroupAndAlternateContent()
        defer { try? FileManager.default.removeItem(at: deck.deletingLastPathComponent()) }

        let grouped = try call("search_text", ["source_path": .string(deck.path), "query": .string("grouped")])
        #expect(grouped.contains("Slide 0, Shape id=11 \"TextBox 10\" (in Group id=10 \"Group 9\"): \"Grouped text\""), "\(grouped)")
        #expect(grouped.contains("Slide 0, Shape id=21 \"TextBox 20\" (in Group id=10 \"Group 9\" > Group id=20 \"Group 19\"): \"Deeply grouped text\""), "\(grouped)")

        let hidden = try call("search_text", ["source_path": .string(deck.path), "query": .string("hidden")])
        #expect(hidden.hasPrefix("No matches found\n"), "text inside a raw element is still not searched: \(hidden)")
        #expect(hidden.contains("Slide 0 有 1 個未建模元素（id=30），其中文字未搜尋"), "\(hidden)")

        let md = try call("export_markdown", ["source_path": .string(deck.path)])
        #expect(md == "# Top level text\n\nGrouped text\n\nDeeply grouped text\n\n"
            + "> **注意：** 此投影片有 1 個未建模元素（id=30），其中文字未匯出\n\n", "\(md)")
    }
}
