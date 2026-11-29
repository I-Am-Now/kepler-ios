import SwiftUI
import UIKit

enum MarkdownBlock: Identifiable, Equatable {
    case prose(id: Int, text: String)
    case code(id: Int, language: String, code: String)

    var id: Int {
        switch self {
        case .prose(let id, _), .code(let id, _, _):
            return id
        }
    }

    static func parse(_ input: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var proseLines: [String] = []
        var codeLines: [String] = []
        var inCode = false
        var codeLang = ""
        var nextId = 0

        func flushProse() {
            let joined = proseLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            proseLines.removeAll(keepingCapacity: true)
            if !joined.isEmpty {
                blocks.append(.prose(id: nextId, text: joined))
                nextId += 1
            }
        }

        func flushCode() {
            let joined = codeLines.joined(separator: "\n")
            codeLines.removeAll(keepingCapacity: true)
            blocks.append(.code(id: nextId, language: codeLang, code: joined))
            nextId += 1
        }

        let lines = input.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCode {
                    flushCode()
                    inCode = false
                    codeLang = ""
                } else {
                    flushProse()
                    inCode = true
                    codeLang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                }
            } else if inCode {
                codeLines.append(line)
            } else {
                proseLines.append(line)
            }
        }

        if inCode {
            flushCode()
        } else {
            flushProse()
        }
        return blocks
    }
}

struct MarkdownMessageView: View {
    let content: String

    var body: some View {
        let blocks = MarkdownBlock.parse(content)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks) { block in
                switch block {
                case .prose(_, let text):
                    proseText(text)
                        .font(.body)
                        .foregroundStyle(KeplerTheme.mainInk)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                case .code(_, let language, let code):
                    CodeBlockCard(language: language, code: code)
                }
            }
        }
    }

    private func proseText(_ raw: String) -> Text {
        if let attributed = try? AttributedString(
            markdown: raw,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        ) {
            return Text(attributed)
        }
        return Text(raw)
    }
}

private struct CodeBlockCard: View {
    let language: String
    let code: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language.lowercased())
                    .font(.caption2.monospaced().weight(.semibold))
                    .foregroundStyle(KeplerTheme.secondaryInk)
                Spacer()
                Button {
                    UIPasteboard.general.string = code
                    Haptics.light()
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(copied ? KeplerTheme.statusSuccess : KeplerTheme.tealAction)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(KeplerTheme.pageSurface.opacity(0.65))

            Divider().background(KeplerTheme.borderSubtle)

            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.footnote.monospaced())
                    .foregroundStyle(KeplerTheme.mainInk)
                    .textSelection(.enabled)
                    .padding(12)
            }
        }
        .background(KeplerTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(KeplerTheme.borderSubtle, lineWidth: 1)
        )
    }
}
