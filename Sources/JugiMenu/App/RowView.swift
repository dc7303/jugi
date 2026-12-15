import JugiMenuCore
import SwiftUI

/// A job's row. The person presses its mark, its name, its line, or the space around them to drag it, so those take no
/// presses of their own.
struct RowView: View {
    let row: Row
    let model: AppModel
    /// Whether the block starts open, for a render.
    var blockOpen = false

    var body: some View {
        let starting = model.starting.contains(row.id)
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(row.mark.symbol)
                .foregroundStyle(row.mark.color)
                .frame(width: 16)
                .accessibilityLabel(row.mark.accessibilityLabel)
                .allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.name).fontWeight(.medium).lineLimit(1).truncationMode(.tail)
                    .allowsHitTesting(false)
                    .modifier(MoveActions(item: .job(row.id), model: model))
                Text(starting ? "Starting…" : row.line)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .allowsHitTesting(false)
                if let block = row.block {
                    BlockView(block: block, expanded: blockOpen)
                    Button("Run again") { model.runNow(row.id) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(starting)
                        .padding(.top, 2)
                }
                if let lastRun = row.lastRun, lastRun.isOpen {
                    LastRunView(lastRun: lastRun, expanded: blockOpen) { model.perform($0, on: row) }
                }
                if model.confirmingDelete == .job(row.id) {
                    DeleteConfirmation(question: "Delete \(row.name) and its run records?") {
                        model.confirmingDelete = nil
                    } delete: {
                        model.delete(row.id)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                RowMenu(row: row, model: model)
            } label: {
                Image(.more)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Actions for \(row.name)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

/// The items of the row's menu.
struct RowMenu: View {
    let row: Row
    let model: AppModel

    var body: some View {
        let targets = model.snapshot.moveTargets(of: row.id)
        ForEach(row.actions, id: \.self) { action in
            if action == .delete { Divider() }
            Button(action.title(opener: model.snapshot.terminals.opener.name)) { model.perform(action, on: row) }
                .disabled(action == .runNow && model.starting.contains(row.id))
            if action == .edit, !targets.isEmpty {
                Menu("Move to") { MoveToItems(targets: targets, model: model) }
            }
        }
    }
}

/// The items of Move to in a row's menu.
struct MoveToItems: View {
    let targets: [MoveTarget]
    let model: AppModel

    var body: some View {
        ForEach(targets) { target in
            Button(target.title) { model.arrange(target.change) }
        }
    }
}

private struct BlockView: View {
    let block: BlockText
    @State private var expanded: Bool
    @State private var headline = Heights()
    @State private var explanation = Heights()

    init(block: BlockText, expanded: Bool) {
        self.block = block
        _expanded = State(initialValue: expanded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if expanded {
                Text(block.headline)
                    .font(.callout)
                    .fontWeight(.semibold)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if !block.explanation.isEmpty {
                    ScrollView {
                        Text(block.explanation)
                            .font(.caption)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .onGeometryChange(for: CGFloat.self, of: \.size.height) { explanation.full = $0 }
                    }
                    .frame(height: min(max(explanation.full, 1), 160))
                }
                fix
                if let command = block.command {
                    Text(block.commandIsCurrent ? "Precheck command in the job's settings now" : "Precheck command")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                    Text(command)
                        .font(.caption.monospaced())
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                link("Show less") { expanded = false }
            } else {
                Text(block.headline)
                    .font(.callout)
                    .fontWeight(.semibold)
                    .truncationMode(.middle)
                    .modifier(Cut(lines: 2, heights: $headline))
                if !block.explanation.isEmpty {
                    Text(block.explanation)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .modifier(Cut(lines: 3, heights: $explanation))
                }
                fix
                if headline.clipped || explanation.clipped || block.command != nil {
                    link("Show more") { expanded = true }
                }
            }
        }
        .padding(.top, 2)
    }

    /// Whole in both states, because it says what to change before Run again.
    @ViewBuilder private var fix: some View {
        if let fix = block.fix {
            Text(fix)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(.top, 2)
        }
    }

    private func link(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.link)
            .font(.caption)
    }
}

/// A last run's box in the layout of a block, with when the run happened, the actions that act on that run, and a
/// control that closes the box.
private struct LastRunView: View {
    let lastRun: LastRunText
    let expanded: Bool
    let perform: (RowAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                BlockView(block: lastRun.text, expanded: expanded)
                Button { perform(.hideWhatWentWrong) } label: { Image(.dismiss).foregroundStyle(.secondary) }
                    .buttonStyle(.borderless)
                    .help("Close")
                    .accessibilityLabel("Close what went wrong")
            }
            Text(lastRun.time)
                .font(.caption)
                .foregroundStyle(.secondary)
            if lastRun.offersConversation || lastRun.offersFolder {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { buttons }
                    VStack(alignment: .leading, spacing: 4) { buttons }
                }
                .controlSize(.small)
                .padding(.top, 2)
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        if lastRun.offersConversation { Button("Open last conversation") { perform(.openConversation) } }
        if lastRun.offersFolder { Button("Show last run in Finder") { perform(.showRunFolder) } }
    }
}

private struct Heights {
    var shown: CGFloat = 0
    var full: CGFloat = 0

    var clipped: Bool { full > shown + 1 }
}

/// SwiftUI does not report whether a Text was cut, so a hidden copy without the line limit measures the full height.
private struct Cut: ViewModifier {
    let lines: Int
    @Binding var heights: Heights

    func body(content: Content) -> some View {
        content
            .lineLimit(lines)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { heights.shown = $0 }
            .background(alignment: .topLeading) {
                content
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .hidden()
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { heights.full = $0 }
            }
    }
}

/// The question that a delete asks, under the row or the heading that it deletes.
struct DeleteConfirmation: View {
    let question: String
    let cancel: () -> Void
    let delete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(question)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel", action: cancel)
                Button("Delete", role: .destructive, action: delete)
            }
            .controlSize(.small)
        }
        .padding(.top, 4)
    }
}
