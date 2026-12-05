import SwiftUI

struct UpdateAvailableView: View {
    let currentVersion: String
    let update: ReleaseUpdate
    let onDownload: () -> Void
    let onOpenReleasePage: () -> Void
    let onSkipVersion: () -> Void
    let onLater: () -> Void

    private var formattedDate: String? {
        guard let date = update.publishedAt else { return nil }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.accentColor.opacity(0.16))
                        .frame(width: 46, height: 46)
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("A New Version of Window Switch Is Available")
                        .font(.system(size: 16, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 6) {
                        Text("v\(currentVersion)")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Image(systemName: "arrow.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text("v\(update.version)")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color.accentColor)

                        if let formattedDate {
                            Text("· \(formattedDate)")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Release Notes")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)

                ScrollView(.vertical, showsIndicators: true) {
                    MarkdownReleaseNotesView(markdown: update.releaseNotes)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(14)
                }
                .frame(height: 230)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                )
            }

            HStack(spacing: 8) {
                Button("Skip This Version", action: onSkipVersion)
                    .foregroundStyle(.secondary)

                Spacer()

                if update.dmgDownloadURL != nil {
                    Button("View on GitHub", action: onOpenReleasePage)
                }

                Button("Later", action: onLater)
                    .keyboardShortcut(.cancelAction)

                Button(update.dmgDownloadURL != nil ? "Download Update" : "Open Download Page", action: onDownload)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
            .padding(.top, 2)
        }
        .padding(22)
        .frame(width: 540)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private enum MarkdownBlock: Identifiable {
    case heading(id: Int, level: Int, text: String)
    case bullet(id: Int, text: String)
    case numbered(id: Int, number: String, text: String)
    case codeBlock(id: Int, code: String)
    case paragraph(id: Int, text: String)

    var id: Int {
        switch self {
        case .heading(let id, _, _),
             .bullet(let id, _),
             .numbered(let id, _, _),
             .codeBlock(let id, _),
             .paragraph(let id, _):
            return id
        }
    }
}

private struct MarkdownReleaseNotesView: View {
    let markdown: String

    private var blocks: [MarkdownBlock] {
        Self.parse(markdown)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.element.id) { index, block in
                switch block {
                case .heading(_, let level, let text):
                    Text(Self.inlineMarkdown(text))
                        .font(.system(size: level <= 2 ? 14 : 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .padding(.top, index == 0 ? 0 : 6)

                case .bullet(_, let text):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.secondary)
                        Text(Self.inlineMarkdown(text))
                            .font(.system(size: 12.5))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, 4)

                case .numbered(_, let number, let text):
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text("\(number).")
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 16, alignment: .trailing)
                        Text(Self.inlineMarkdown(text))
                            .font(.system(size: 12.5))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, 2)

                case .codeBlock(_, let code):
                    Text(code)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.black.opacity(0.25))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                        )
                        .padding(.leading, 14)

                case .paragraph(_, let text):
                    Text(Self.inlineMarkdown(text))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private static func inlineMarkdown(_ text: String) -> AttributedString {
        if let parsed = try? AttributedString(
            markdown: text,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        ) {
            return parsed
        }
        return AttributedString(text)
    }

    private static func parse(_ raw: String) -> [MarkdownBlock] {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        var blocks: [MarkdownBlock] = []
        var nextID = 0
        var i = 0

        func allocID() -> Int {
            defer { nextID += 1 }
            return nextID
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                i += 1
                continue
            }

            // Fenced code block (``` ...)
            if trimmed.hasPrefix("```") {
                var codeLines: [String] = []
                i += 1
                while i < lines.count {
                    let innerTrimmed = lines[i].trimmingCharacters(in: .whitespaces)
                    if innerTrimmed.hasPrefix("```") {
                        i += 1
                        break
                    }
                    codeLines.append(lines[i])
                    i += 1
                }
                let joined = stripCommonIndent(codeLines).joined(separator: "\n")
                if !joined.isEmpty {
                    blocks.append(.codeBlock(id: allocID(), code: joined))
                }
                continue
            }

            // Heading (# .. ####)
            if let (level, headingText) = parseHeading(trimmed) {
                blocks.append(.heading(id: allocID(), level: level, text: headingText))
                i += 1
                continue
            }

            // Unordered list item (- / * / •)
            if let bulletText = parseBullet(trimmed) {
                blocks.append(.bullet(id: allocID(), text: bulletText))
                i += 1
                continue
            }

            // Ordered list item (1. / 2. ...)
            if let (number, itemText) = parseNumbered(trimmed) {
                blocks.append(.numbered(id: allocID(), number: number, text: itemText))
                i += 1
                continue
            }

            // Paragraph (merge consecutive plain lines)
            var paragraphLines: [String] = [trimmed]
            i += 1
            while i < lines.count {
                let nextTrimmed = lines[i].trimmingCharacters(in: .whitespaces)
                if nextTrimmed.isEmpty
                    || nextTrimmed.hasPrefix("```")
                    || parseHeading(nextTrimmed) != nil
                    || parseBullet(nextTrimmed) != nil
                    || parseNumbered(nextTrimmed) != nil {
                    break
                }
                paragraphLines.append(nextTrimmed)
                i += 1
            }
            blocks.append(.paragraph(id: allocID(), text: paragraphLines.joined(separator: " ")))
        }

        return blocks
    }

    private static func parseHeading(_ line: String) -> (Int, String)? {
        var hashes = 0
        for ch in line {
            if ch == "#" {
                hashes += 1
            } else {
                break
            }
        }
        guard (1...6).contains(hashes) else { return nil }
        let rest = line.dropFirst(hashes)
        guard rest.first == " " else { return nil }
        let title = rest.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return nil }
        return (hashes, title)
    }

    private static func parseBullet(_ line: String) -> String? {
        for prefix in ["- ", "* ", "• "] {
            if line.hasPrefix(prefix) {
                let text = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
                return text.isEmpty ? nil : text
            }
        }
        return nil
    }

    private static func parseNumbered(_ line: String) -> (String, String)? {
        guard let dotIdx = line.firstIndex(of: ".") else { return nil }
        let numPart = line[..<dotIdx]
        guard !numPart.isEmpty, numPart.allSatisfy(\.isNumber) else { return nil }
        let afterDot = line.index(after: dotIdx)
        guard afterDot < line.endIndex, line[afterDot] == " " else { return nil }
        let text = line[line.index(after: afterDot)...].trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return (String(numPart), text)
    }

    private static func stripCommonIndent(_ lines: [String]) -> [String] {
        let nonEmpty = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let minIndent = nonEmpty.map { line -> Int in
            line.prefix(while: { $0 == " " || $0 == "\t" }).count
        }.min() ?? 0
        guard minIndent > 0 else { return lines }
        return lines.map { line in
            line.count >= minIndent ? String(line.dropFirst(minIndent)) : line.trimmingCharacters(in: .whitespaces)
        }
    }
}
