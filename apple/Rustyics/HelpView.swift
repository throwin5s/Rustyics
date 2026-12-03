import SwiftUI

/// One line of the bundled guide, already classified.
struct HelpBlock: Identifiable {
    enum Kind {
        case title
        case section
        case body
        case bullet
        case code
        case rule
    }

    let id = UUID()
    let kind: Kind
    let text: String
}

/// The project's README.md, copied into the app bundle by the target's
/// resources phase, read and turned into blocks the sheet can draw.
enum HelpReader {
    static let missing = [
        HelpBlock(kind: .body, text: "The bundled guide could not be read. It is the project's README.md, copied into the app by the resources phase.")
    ]

    static func load() -> [HelpBlock] {
        guard let url = Bundle.main.url(forResource: "README", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8)
        else { return missing }
        let blocks = parse(text)
        return blocks.isEmpty ? missing : blocks
    }

    static func parse(_ text: String) -> [HelpBlock] {
        var blocks: [HelpBlock] = []
        var code: [String] = []
        var inCode = false

        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)

            if line.hasPrefix("```") {
                if inCode, !code.isEmpty {
                    blocks.append(HelpBlock(kind: .code, text: code.joined(separator: "\n")))
                }
                code = []
                inCode.toggle()
                continue
            }
            if inCode {
                code.append(raw)
                continue
            }
            if line.isEmpty {
                continue
            }
            if line.hasPrefix("# ") {
                blocks.append(HelpBlock(kind: .title, text: String(line.dropFirst(2))))
            } else if line.hasPrefix("## ") {
                blocks.append(HelpBlock(kind: .section, text: String(line.dropFirst(3))))
            } else if line == "---" {
                blocks.append(HelpBlock(kind: .rule, text: ""))
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                blocks.append(HelpBlock(kind: .bullet, text: String(line.dropFirst(2))))
            } else if line.hasPrefix("![") {
                // The badge line is decoration for GitHub, not for the sheet.
                continue
            } else {
                blocks.append(HelpBlock(kind: .body, text: line))
            }
        }
        if inCode, !code.isEmpty {
            blocks.append(HelpBlock(kind: .code, text: code.joined(separator: "\n")))
        }
        return blocks
    }
}

/// The guide, in a glass sheet over the dark backdrop.
struct HelpView: View {
    @Environment(\.dismiss) private var dismiss
    private let blocks = HelpReader.load()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Theme.row) {
                Theme.SectionLabel(text: "Rustyics · Guide")
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
                    .tint(Theme.accent)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, Theme.inset)
            .padding(.top, Theme.inset)
            .padding(.bottom, Theme.block)

            ScrollView {
                VStack(alignment: .leading, spacing: Theme.row) {
                    ForEach(blocks) { block in
                        view(for: block)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.inset)
                .padding(.bottom, Theme.inset)
            }
            .scrollIndicators(.never)
        }
        .frame(width: 620, height: 560)
        .background { Theme.Backdrop() }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private func view(for block: HelpBlock) -> some View {
        switch block.kind {
        case .title:
            Text(block.text)
                .font(.system(size: 25, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
        case .section:
            Text(block.text)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.accent)
                .padding(.top, Theme.tight)
        case .body:
            Text(inline(block.text))
                .font(.system(size: 12.5, design: .rounded))
                .foregroundStyle(.white.opacity(0.66))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        case .bullet:
            HStack(alignment: .top, spacing: Theme.tight) {
                Text("•")
                    .font(.system(size: 12.5, design: .rounded))
                    .foregroundStyle(Theme.accent.opacity(0.8))
                Text(inline(block.text))
                    .font(.system(size: 12.5, design: .rounded))
                    .foregroundStyle(.white.opacity(0.66))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        case .code:
            Text(block.text)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.white.opacity(0.8))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.block)
                .padding(.vertical, Theme.row)
                .background(.white.opacity(0.06), in: Theme.tile)
        case .rule:
            Rectangle()
                .fill(.white.opacity(0.08))
                .frame(height: 1)
        }
    }

    /// Bold and inline code come through; the badge images never get this far.
    private func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}
