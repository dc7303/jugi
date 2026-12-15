import JugiMenuCore
import SwiftUI

/// The panel's list: the rows of the jobs that need attention, then the other rows above the first heading, then each
/// heading with its rows. The person arranges it by dragging a row or a heading, and a line shows where it will land.
struct JobList: View {
    let model: AppModel
    @State private var height: CGFloat = 0
    /// From where to where down the list each item is.
    @State private var spans: [ListItem: ClosedRange<Double>] = [:]
    @State private var drag: Drag?

    /// The list scrolls once it is taller.
    private static let tallest: CGFloat = 480
    private static let lineThickness = 2.0
    private nonisolated static let space = "list"

    private var snapshot: Snapshot { model.snapshot }

    /// Where `item` lands for a pointer at `height` while the part `showing` of the list shows. A place at the very edge
    /// of that part counts, within half the line's thickness, however the edge and the rows were rounded.
    private func drop(of item: Dragged, at height: Double, showing: ClosedRange<Double>) -> Drop? {
        let reach = Self.lineThickness / 2
        return snapshot.drop(of: item, at: height, spans: spans, showing: (showing.lowerBound - reach)...(showing.upperBound + reach))
    }

    /// How far down the list the line that shows where the dragged row will land is drawn, wholly inside the part of the
    /// list that shows.
    private var dropLine: Double? {
        guard let drag, let height = drag.height, let drop = drop(of: drag.item, at: height, showing: drag.showing) else { return nil }
        return min(max(drop.line - Self.lineThickness / 2, drag.showing.lowerBound), drag.showing.upperBound - Self.lineThickness)
    }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(entries) { entry in
                        view(entry)
                            .opacity(drag.map { entry.moves(with: $0.item) } == true ? 0.4 : 1)
                            .onGeometryChange(for: ClosedRange<Double>.self) { proxy in
                                let frame = proxy.frame(in: .named(Self.space))
                                return frame.minY...frame.maxY
                            } action: { span in
                                spans[entry.id] = span
                            }
                    }
                }
                .coordinateSpace(.named(Self.space))
                .background {
                    DragSurface { height in
                        snapshot.grabbed(at: height, spans: spans)
                    } drag: { drag in
                        self.drag = drag
                    } drop: { item, height, showing in
                        if let drop = drop(of: item, at: height, showing: showing) { model.arrange(drop.change) }
                    }
                }
                .overlay(alignment: .top) {
                    if let dropLine {
                        Capsule()
                            .fill(Color.accentColor)
                            .frame(height: Self.lineThickness)
                            .padding(.horizontal, 8)
                            .offset(y: dropLine)
                            .allowsHitTesting(false)
                    }
                }
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
            }
            .frame(height: min(height, Self.tallest))
            .onChange(of: model.renaming) { _, heading in
                guard let group = snapshot.groups.first(where: { $0.id == heading }) else { return }
                scroll.scrollTo(group.rows.isEmpty ? ListItem.hint(group.id) : .heading(group.id))
            }
        }
    }

    /// An item of the list with what the list draws for it.
    private struct Entry: Identifiable {
        enum Kind {
            case row(Row)
            case heading(RowGroup)
            case hint
        }

        let id: ListItem
        let kind: Kind
        /// The heading that the item is under, or is.
        let heading: HeadingID?
        /// Whether a line separates it from the item above.
        let divided: Bool

        /// Whether the item moves when the person drags `dragged`: the row itself, or a heading with all that is under it.
        func moves(with dragged: Dragged) -> Bool {
            switch dragged {
            case .job(let job): id == .job(job)
            case .heading(let dragged): heading == dragged
            }
        }
    }

    private var entries: [Entry] {
        var entries = (snapshot.pinned + snapshot.loose).enumerated().map { index, row in
            Entry(id: .job(row.id), kind: .row(row), heading: nil, divided: index > 0)
        }
        for group in snapshot.groups {
            entries.append(Entry(id: .heading(group.id), kind: .heading(group), heading: group.id, divided: !entries.isEmpty))
            if group.rows.isEmpty { entries.append(Entry(id: .hint(group.id), kind: .hint, heading: group.id, divided: false)) }
            for (index, row) in group.rows.enumerated() {
                entries.append(Entry(id: .job(row.id), kind: .row(row), heading: group.id, divided: index > 0))
            }
        }
        return entries
    }

    @ViewBuilder
    private func view(_ entry: Entry) -> some View {
        switch entry.kind {
        case .row(let row):
            VStack(spacing: 0) {
                if entry.divided { Divider().padding(.leading, 36) }
                RowView(row: row, model: model)
            }
        case .heading(let group):
            VStack(spacing: 0) {
                if entry.divided { Divider() }
                HeadingView(group: group, model: model)
            }
        case .hint:
            Text("Drag jobs here")
                .font(.callout)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 36)
                .padding(.trailing, 12)
                .padding(.top, 2)
                .padding(.bottom, 8)
                .allowsHitTesting(false)
        }
    }
}

/// A heading as the title of the rows under it, with its menu. The person presses its name to drag it with its rows.
private struct HeadingView: View {
    let group: RowGroup
    let model: AppModel

    /// How far inside its border a small text field starts its text.
    private static let fieldInset: CGFloat = 6

    var body: some View {
        HStack(spacing: 8) {
            if model.renaming == group.id {
                // The field's border stands out to the left, so that the name stays where it was.
                NameField(name: group.name) { model.endRenaming(group.id, name: $0) }
                    .frame(maxWidth: .infinity)
                    .padding(.leading, -Self.fieldInset)
            } else {
                Text(group.name)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .allowsHitTesting(false)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                    .modifier(MoveActions(item: .heading(group.id), model: model))
            }
            Menu {
                HeadingMenu(group: group, model: model)
            } label: {
                Image(.more)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Actions for the heading \(group.name)")
        }
        .frame(height: 22)
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 2)
    }
}

/// The items of a heading's menu.
struct HeadingMenu: View {
    let group: RowGroup
    let model: AppModel

    var body: some View {
        Button("Rename Heading") { model.renaming = group.id }
        Button("Delete Heading") { model.arrange(.deleteHeading(group.id)) }
    }
}

/// Lets a person who does not drag move a row or a heading one place up or down the list, with accessibility actions
/// on its name.
struct MoveActions: ViewModifier {
    let item: Dragged
    let model: AppModel

    func body(content: Content) -> some View {
        let up = model.snapshot.step(item, up: true), down = model.snapshot.step(item, up: false)
        content.accessibilityActions {
            if let up { Button("Move up") { model.arrange(up) } }
            if let down { Button("Move down") { model.arrange(down) } }
        }
    }
}
