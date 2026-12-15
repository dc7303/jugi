import AppKit
import JugiCore
import JugiMenuCore
import SwiftUI

@MainActor
final class FormWindow {
    static let size = NSSize(width: 480, height: 700)
    private var window: NSWindow?

    func show(_ form: JobForm, model: AppModel) {
        let window = self.window ?? NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: true
        )
        self.window = window
        window.isReleasedWhenClosed = false
        window.title = form.editing == nil ? "New Job" : "Edit Job"
        let view = JobFormView(form: form, calendar: model.setup.calendar) { [weak window] form throws(FormError) in
            try model.save(form)
            window?.close()
        } cancel: { [weak window] in
            window?.close()
        }
        window.contentViewController = NSHostingController(rootView: view)
        window.setContentSize(Self.size)
        window.contentMinSize = NSSize(width: 420, height: 360)
        window.center()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }
}

struct JobFormView: View {
    @State private var form: JobForm
    @State private var advanced: Bool
    @State private var error: FormError?
    let calendar: Calendar
    let save: (JobForm) throws(FormError) -> Void
    let cancel: () -> Void

    /// `error` shows the form as after a save that failed with it.
    init(
        form: JobForm, advanced: Bool = false, error: FormError? = nil, calendar: Calendar,
        save: @escaping (JobForm) throws(FormError) -> Void, cancel: @escaping () -> Void
    ) {
        _form = State(initialValue: form)
        _advanced = State(initialValue: advanced)
        _error = State(initialValue: error)
        self.calendar = calendar
        self.save = save
        self.cancel = cancel
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $form.name, prompt: Text("Shown in the menu"))
                    problem(.name)
                    TextField("ID", text: $form.id, prompt: Text("Made from the name"))
                        .disabled(form.editing != nil)
                    problem(.id)
                    if !form.headings.isEmpty {
                        Picker("Heading", selection: $form.heading) {
                            Text("No heading").tag(HeadingID?.none)
                            ForEach(form.headings) { Text($0.name).tag(HeadingID?.some($0.id)) }
                        }
                    }
                    Picker("Agent", selection: $form.agent) {
                        ForEach(form.agentChoices, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    if form.runsAgent {
                        TextField("Model", text: $form.model, prompt: Text("Default"))
                        choicePicker("Effort", selection: $form.effort, choices: form.effortChoices)
                    }
                }
                Section {
                    Picker("Repeats", selection: $form.repeats) {
                        ForEach(JobForm.Repeats.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    switch form.repeats {
                    case .hourly:
                        EmptyView()
                    case .daily, .weekdays:
                        TextField("Time", text: $form.time, prompt: Text("HH:MM"))
                    case .custom:
                        TextField("Cron expression", text: $form.cron, prompt: Text("0 9 * * 1-5"))
                    }
                    switch form.preview(now: Date(), calendar: calendar) {
                    case .nextRun(let text):
                        Text(text).font(.callout).foregroundStyle(.secondary)
                    case .problem(let text):
                        Text(text).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Section {
                    LabeledContent("Working folder") {
                        HStack {
                            TextField("Working folder", text: $form.cwd, prompt: Text("Folder the job runs in"))
                                .labelsHidden()
                                .truncationMode(.head)
                            Button("Choose…", action: chooseFolder)
                        }
                        .disabled(form.kept.cwd)
                    }
                    kept(.cwd)
                    problem(.cwd)
                }
                if form.runsAgent {
                    Section("Prompt") {
                        TextEditor(text: $form.prompt)
                            .font(.body)
                            .frame(minHeight: 110)
                            .accessibilityLabel("Prompt")
                        problem(.prompt)
                    }
                } else {
                    Section("Command") {
                        TextEditor(text: $form.command)
                            .font(.body.monospaced())
                            .frame(minHeight: 110)
                            .accessibilityLabel("Command")
                        Text("/bin/sh runs it in the working folder with the environment variables of your login shell, without its aliases and functions.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        problem(.command)
                    }
                }
                Section {
                    DisclosureGroup("Advanced", isExpanded: $advanced) {
                        TextField("Precheck command", text: $form.precheck, prompt: Text("None"))
                        TextField("Time limit (minutes)", text: $form.timeoutMinutes)
                        problem(.timeoutMinutes)
                        TextField("Catch-up window (minutes)", text: $form.catchUpMinutes)
                        problem(.catchUpMinutes)
                        TextField("Keep history (days)", text: $form.historyDays)
                        problem(.historyDays)
                        TextField("Keep logs (days)", text: $form.logDays)
                        problem(.logDays)
                        if form.runsAgent {
                            choicePicker("Permission", selection: $form.permission, choices: form.permissionChoices)
                        }
                        lines("Environment", text: $form.env, hint: "One KEY=VALUE per line")
                        kept(.env)
                        problem(.env)
                        if form.runsAgent {
                            lines("Extra arguments", text: $form.extraArgs, hint: "One argument per line")
                                .disabled(form.kept.extraArgs)
                            kept(.extraArgs)
                        }
                    }
                }
                if let error, error.field == nil {
                    Section {
                        Text(error.message).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Save") {
                    do throws(FormError) {
                        try save(form)
                    } catch {
                        self.error = error
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
    }

    @ViewBuilder
    private func problem(_ field: FormError.Field) -> some View {
        if let message = error?.message(under: field) {
            Text(message)
                .font(.callout)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func kept(_ field: FormError.Field) -> some View {
        if let note = form.keptNote(field) {
            Text(note)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func choicePicker(_ title: String, selection: Binding<String>, choices: [String]) -> some View {
        Picker(title, selection: selection) {
            ForEach(choices, id: \.self) { Text($0.isEmpty ? "Default" : $0).tag($0) }
        }
    }

    private func lines(_ title: String, text: Binding<String>, hint: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            TextEditor(text: text)
                .font(.body.monospaced())
                .frame(minHeight: 54)
                .accessibilityLabel(title)
            Text(hint).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        let current = (form.cwd as NSString).expandingTildeInPath
        if !current.isEmpty { panel.directoryURL = URL(filePath: current, directoryHint: .isDirectory) }
        if panel.runModal() == .OK, let url = panel.url { form.cwd = url.path }
    }
}
