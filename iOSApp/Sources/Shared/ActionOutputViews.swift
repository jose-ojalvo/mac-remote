import PhoneCore
import RemoteKit
import SwiftUI

/// The parsed output: message, data list, table, JSON or lines.
struct FormattedOutput: View {
    let output: ActionOutput
    let succeeded: Bool

    var body: some View {
        Group {
            switch output {
            case .empty:
                Text(ActionResultText.empty(succeeded: succeeded))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .card()
            case .message(let text):
                Text(text)
                    .font(.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .card()
            case .keyValues(let pairs):
                KeyValueList(pairs: pairs)
            case .sections(let sections):
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(section.title)
                                .font(.headline)
                                .accessibilityAddTraits(.isHeader)
                            KeyValueList(pairs: section.pairs)
                        }
                    }
                }
            case .table(let table):
                OutputTable(table: table)
            case .json(let text):
                ScrollView(.horizontal) {
                    Text(text)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                }
                .card()
            case .lines(let lines):
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        if line.isEmpty {
                            Spacer().frame(height: 4)
                        } else {
                            Text(line)
                                .font(.callout)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .card()
            }
        }
        .accessibilityIdentifier("result.output")
    }
}

/// «Key: value» as a data sheet; percentages get their bar.
struct KeyValueList: View {
    let pairs: [ActionOutput.KeyValue]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(pairs.enumerated()), id: \.offset) { index, pair in
                if index > 0 { Divider() }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(pair.key).foregroundStyle(.secondary)
                        Spacer(minLength: 12)
                        Text(pair.value)
                            .fontWeight(.semibold)
                            .monospacedDigit()
                            .multilineTextAlignment(.trailing)
                            .textSelection(.enabled)
                    }
                    if let fraction = ActionOutput.percentage(pair.value) {
                        UsageBar(fraction: fraction)
                    }
                }
                .padding(.vertical, 10)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }
}

struct UsageBar: View {
    let fraction: Double

    var body: some View {
        ProgressView(value: fraction)
            .tint(fraction >= 0.9 ? .red : fraction >= 0.75 ? .orange : .accentColor)
            .accessibilityHidden(true)
    }
}

/// Table with a fixed header, right-aligned numbers and horizontal scrolling if it doesn't fit.
struct OutputTable: View {
    let table: ActionOutput.Table

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(table.headers.enumerated()), id: \.offset) { column, header in
                        Text(header)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)
                            .gridColumnAlignment(table.numericColumns.contains(column) ? .trailing : .leading)
                            .padding(.vertical, 8)
                    }
                }
                Divider().gridCellUnsizedAxes(.horizontal)
                ForEach(Array(table.rows.enumerated()), id: \.offset) { index, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { column, cell in
                            cellView(cell, numeric: table.numericColumns.contains(column))
                        }
                    }
                    .padding(.vertical, 8)
                    if index < table.rows.count - 1 {
                        Divider().gridCellUnsizedAxes(.horizontal)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
        }
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder
    private func cellView(_ cell: String, numeric: Bool) -> some View {
        if numeric, let fraction = ActionOutput.percentage(cell) {
            HStack(spacing: 6) {
                ProgressView(value: fraction)
                    .frame(width: 44)
                    .tint(fraction >= 0.9 ? .red : fraction >= 0.75 ? .orange : .accentColor)
                Text(cell).monospacedDigit()
            }
            .font(.callout)
        } else {
            Text(ActionOutput.displayCell(cell))
                .font(.callout)
                .monospacedDigit()
                .fontWeight(numeric ? .medium : .regular)
                .lineLimit(1)
                .textSelection(.enabled)
        }
    }
}

struct RawOutput: View {
    let text: String

    var body: some View {
        ScrollView(.horizontal) {
            Text(ActionResultText.raw(text))
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
                .accessibilityIdentifier("result.raw")
        }
        .card()
    }
}

extension View {
    /// A rounded card on the grouped background.
    func card() -> some View {
        padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }
}
