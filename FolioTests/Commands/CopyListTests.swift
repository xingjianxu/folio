import Foundation
import Testing
@testable import Folio

@MainActor
struct CopyListTests {
    private func selection(_ names: [String]) throws -> CopyAsSelection {
        let items = names.map { BrowserItem(id: $0, name: $0, kind: .file) }
        return try #require(CopyAsSelection(items: items, location: nil))
    }

    @Test func listFormatsKeepEmbeddedPunctuationAndRowBoundaries() throws {
        let names = ["a,\"中\"\n|b", "a\\|*_[x]<&>\r\nend", "last"]
        let selected = try selection(names)
        let rows = try #require(selected.values(.name))
        #expect(CopyListFormat.lines.render(rows, header: "") == names.joined(separator: "\n"))
        #expect(CopyListFormat.spaces.render(rows, header: "") == names.joined(separator: " "))
        #expect(CopyListFormat.commas.render(rows, header: "") == names.joined(separator: ", "))
        let csv = CopyListFormat.csv.render(rows, header: "")
        #expect(csv == "\"a,\"\"中\"\"\n|b\"\r\n\"a\\|*_[x]<&>\r\nend\"\r\n\"last\"")
        let json = try #require(CopyListFormat.json.render(rows, header: ""))
        #expect(try JSONDecoder().decode([String].self, from: Data(json.utf8)) == names)
        let table = CopyListFormat.markdown.render(rows, header: "列|名")
        #expect(table == #"""
        | 列\|名 |
        | --- |
        | a,"中"<br>\|b |
        | a\\\|\*\_\[x\]&lt;&amp;&gt;<br>end |
        | last |
        """#)
    }

    @Test func attributesUseBrowserLabelsAndMissingNativePathsDisablePresets() throws {
        let file = BrowserItem(id: "a", name: "甲.txt", kind: .file, byteCount: 128,
                               modifiedAt: Date(timeIntervalSince1970: 123456789))
        let folder = BrowserItem(id: "b", name: "资料.2026", kind: .directory)
        let selected = try #require(CopyAsSelection(items: [file, folder], location: nil))
        let preset = CopyPreset(name: "文件属性", template: "{{stem}}:{{type}} {{size}} {{modified}}", format: .json)
        let output = try #require(preset.text(in: selected))
        let values = try JSONDecoder().decode([String].self, from: Data(output.utf8))
        #expect(values == ["甲:TXT \(file.sizeLabel) \(file.modifiedLabel)", "资料.2026:文件夹 — —"])
        #expect(selected.firstRow.items.map(\.id) == ["a"])
        for key in ["path", "relativePath", "fileURL", "parent", "shell", "markdown", "image"] {
            let invalid = CopyPreset(name: key, template: "{{name}} {{\(key)}}")
            #expect(!invalid.supports(selected))
            #expect(invalid.text(in: selected) == nil)
        }
    }

    @Test func templateSubstitutionIsSinglePassAndDoesNotEvaluateText() throws {
        let rows = try selection(["{{path}}", "$(whoami)"])
        let preset = CopyPreset(name: "测试", template: "$(echo {{name}}) $HOME {{name}}")
        #expect(preset.text(in: rows) == "$(echo {{path}}) $HOME {{path}}\n$(echo $(whoami)) $HOME $(whoami)")
        let store = CopyPresetStore(defaults: nil)
        for template in ["{{unknown}}", "{{1+1}}", "{{run('id')}}", "{{name}}}}", "{{name", "}}", ""] {
            let invalid = CopyPreset(name: "无效", template: template)
            #expect(store.problem(invalid) != nil)
            #expect(invalid.text(in: rows) == nil)
            store.save(invalid)
        }
        #expect(store.presets.isEmpty)
        let problem = store.problem(CopyPreset(name: "未知", template: "{{unknown}}"))
        #expect(problem?.contains("未知占位符：{{unknown}}") == true)
    }

    @Test func presetStorePersistsEditsAndRejectsAmbiguousNames() throws {
        let suite = "Folio.CopyListTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CopyPresetStore(defaults: defaults)
        var preset = CopyPreset(name: "说明", template: "{{name}}|{{type}}", format: .markdown)
        store.save(preset)
        store.save(CopyPreset(name: " 说明 "))
        store.save(CopyPreset(name: " "))
        let restored = CopyPresetStore(defaults: defaults)
        #expect(restored.presets == [preset])
        preset.name = "新版"
        preset.format = .csv
        restored.save(preset)
        let edited = CopyPresetStore(defaults: defaults)
        #expect(edited.presets == [preset])
        edited.remove(preset.id)
        #expect(CopyPresetStore(defaults: defaults).presets.isEmpty)
    }
}
