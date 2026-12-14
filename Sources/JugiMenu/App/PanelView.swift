import AppKit
import JugiMenuCore
import SwiftUI

struct PanelView: View {
    static let width: CGFloat = 340

    let model: AppModel
    @State private var rowsHeight: CGFloat = 0

    var body: some View {
        let snapshot = model.snapshot
        VStack(alignment: .leading, spacing: 0) {
            header
            if let banner = model.banner {
                BannerView(text: banner.text, background: .red.opacity(0.12)) { model.banner = nil }
            }
            if snapshot.notice != nil || model.schedulerChange != nil {
                NoticeView(notice: snapshot.notice, progress: model.schedulerChange?.progress) { model.turnScheduler(.on) }
            }
            if let notice = snapshot.terminals.notice {
                BannerView(text: notice, background: .quaternary.opacity(0.5)) { model.chooseTerminal(nil) }
            }
            if !snapshot.rows.isEmpty {
                Divider()
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(snapshot.rows) { row in
                            if row.id != snapshot.rows.first?.id { Divider().padding(.leading, 36) }
                            RowView(row: row, model: model)
                        }
                    }
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { rowsHeight = $0 }
                }
                .frame(height: min(rowsHeight, 480))
            }
            if !snapshot.problems.isEmpty {
                Divider()
                ProblemsView(problems: snapshot.problems)
            }
            if let message = snapshot.emptyMessage {
                EmptyStateView(text: message) { model.newJob() }
            }
        }
        .frame(width: Self.width)
        .onAppear { model.refresh() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("jugi").font(.headline)
            Spacer()
            Button { model.newJob() } label: { Image(.add) }
                .buttonStyle(.borderless)
                .help("New job")
                .accessibilityLabel("New job")
            Menu {
                PanelMenu(model: model)
            } label: {
                Image(.more)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("More")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

/// The items of the panel's menu, which are all actions. The settings are in the Settings window.
struct PanelMenu: View {
    let model: AppModel

    var body: some View {
        Button("Open jugi folder") { model.openJugiFolder() }
        Button("Settings…") { model.openSettings() }
            .keyboardShortcut(",")
        if model.snapshot.notice?.kind != .off {
            Button("Turn off automatic runs") { model.turnScheduler(.off) }
                .disabled(model.schedulerChange != nil)
        }
        Divider()
        Button("Quit jugi") { NSApp.terminate(nil) }
    }
}

private struct BannerView<Background: ShapeStyle>: View {
    let text: String
    let background: Background
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Text(text)
                .font(.callout)
                .lineLimit(6)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: dismiss) { Image(.dismiss).foregroundStyle(.secondary) }
                .buttonStyle(.borderless)
                .accessibilityLabel("Dismiss")
        }
        .padding(8)
        .background(background, in: RoundedRectangle(cornerRadius: 6))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }
}

/// The notice about automatic runs, and what the app is doing while `jugi scheduler` runs.
private struct NoticeView: View {
    let notice: Notice?
    let progress: String?
    let act: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let notice {
                HStack(spacing: 6) {
                    if notice.kind == .broken { Image(.attention).foregroundStyle(.orange) }
                    Text(notice.title).fontWeight(.semibold)
                }
                ForEach(notice.lines, id: \.self) { line in
                    Text(line)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                if let fix = notice.fix {
                    Text(fix)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .padding(.top, 2)
                }
            }
            if let progress {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(progress).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, notice == nil ? 0 : 2)
            } else if let title = notice?.actionTitle {
                Button(title, action: act)
                    .controlSize(.small)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }
}

private struct ProblemsView: View {
    let problems: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("jugi could not read some files").font(.callout).fontWeight(.semibold)
            ForEach(problems, id: \.self) { problem in
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
    }
}

private struct EmptyStateView: View {
    let text: String
    let newJob: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Text(text)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("New job", action: newJob)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
    }
}
