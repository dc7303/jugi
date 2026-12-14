import AppKit
import JugiCore
import JugiMenuCore
import SwiftUI

@MainActor
func render(to folder: URL, setup: AppSetup) throws -> [URL] {
    NSApplication.shared.setActivationPolicy(.prohibited)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let model = AppModel(setup: setup, launchd: setup.askLaunchd())
    var pictures: [URL] = []
    func draw(_ name: String, size: NSSize? = nil, _ view: some View) throws {
        let url = folder.appending(component: name)
        try picture(of: view, size: size, to: url)
        pictures.append(url)
    }
    try draw("icon.png", MenuBarIcon(model: model).padding(6).background(Color(white: 0.92)))
    for (name, scale) in [("icon-looks.png", 2), ("icon-looks-1x.png", 1)] {
        let url = folder.appending(component: name)
        try drawLooks(scale: scale, to: url)
        pictures.append(url)
    }
    try draw("panel.png", PanelView(model: model).background(Color(nsColor: .windowBackgroundColor)))
    try draw("menu-panel.png", menuItems(PanelMenu(model: model)))
    // The Settings window as Jugi.app shows it before macOS asked about notifications, when macOS does not allow them,
    // and when it waits for the person to allow opening at login, and as an app without a notification center or a
    // login item shows it, such as `swift run JugiMenu`. Render asks macOS about neither.
    for (name, permission, login) in [
        ("settings.png", .notAsked, .notRegistered),
        ("settings-notifications-refused.png", .refused, .notRegistered),
        ("settings-login-needs-approval.png", .allowed, .requiresApproval),
        ("settings-greyed-out.png", nil, nil),
    ] as [(String, NotificationPermission?, LoginItemStatus?)] {
        model.notificationPermission = permission
        model.loginStatus = login
        try draw(name, SettingsView(model: model).background(Color(nsColor: .windowBackgroundColor)))
    }
    // After macOS refused to turn Start at login on, which the panel's banner also says.
    model.notificationPermission = .notAsked
    model.loginStatus = .notRegistered
    model.banner = Banner("macOS did not let jugi open at login: Operation not permitted", about: .openAtLogin)
    try draw("settings-login-failed.png", SettingsView(model: model).background(Color(nsColor: .windowBackgroundColor)))
    model.banner = nil
    model.notificationPermission = nil
    model.loginStatus = nil
    try draw("menu-terminals.png", menuItems(TerminalMenu(model: model)))
    if let row = model.snapshot.rows.first(where: { $0.actions.contains(.openConversation) }) {
        try draw("menu-row.png", menuItems(RowMenu(row: row, model: model)))
    }
    // While jugi scheduler runs: on from the notice when there is one, and off from the menu when there is none.
    model.schedulerChange = model.snapshot.notice == nil ? .off : .on
    try draw("panel-scheduler.png", PanelView(model: model).background(Color(nsColor: .windowBackgroundColor)))
    model.schedulerChange = nil
    // The first blocked row, closed and open.
    if let row = model.snapshot.rows.first(where: { $0.block != nil }) {
        for (name, open) in [("row-block.png", false), ("row-block-open.png", true)] {
            try draw(name, RowView(row: row, model: model, blockOpen: open).frame(width: PanelView.width).background(Color(nsColor: .windowBackgroundColor)))
        }
    }
    // Each row whose last run went wrong, after Show what went wrong.
    for row in model.snapshot.rows where row.lastRun != nil {
        model.perform(.showWhatWentWrong, on: row)
        guard let open = model.snapshot.rows.first(where: { $0.id == row.id }), open.lastRun?.isOpen == true else {
            throw RenderError("\(row.id): Show what went wrong did not open the box")
        }
        try draw("row-last-run-\(row.id).png", RowView(row: open, model: model).frame(width: PanelView.width).background(Color(nsColor: .windowBackgroundColor)))
    }
    try draw("form-new.png", size: FormWindow.size, formView(JobForm(), advanced: false, setup: setup))
    let tall = NSSize(width: FormWindow.size.width, height: 1000)
    // A new command job, with Advanced open to show which fields of an agent it hides.
    var command = JobForm()
    command.name = "Cost report"
    command.agent = .command
    command.cwd = setup.store.home.path
    command.command = "python3 scripts/cost_report.py --post"
    try draw("form-new-command.png", size: tall, formView(command, advanced: true, setup: setup))
    // The form after a save that failed, with each kind of message it shows.
    func drawRefused(_ name: String, size: NSSize = FormWindow.size, _ form: JobForm, advanced: Bool = false) throws {
        do throws(FormError) {
            try form.check(in: setup.store)
        } catch {
            return try draw(name, size: size, formView(form, advanced: advanced, error: error, setup: setup))
        }
        throw RenderError("\(name): the form passed the checks of a save")
    }
    var new = JobForm()
    new.name = "주간 보고"
    new.cwd = setup.store.home.path
    new.prompt = "Summarize the week."
    try drawRefused("form-new-id.png", new)
    new.name = " "
    try drawRefused("form-new-name.png", new)
    new.name = "Weekly report"
    new.repeats = .custom
    new.cron = "61 9 * * 1"
    try drawRefused("form-new-schedule.png", new)
    if let id = model.snapshot.rows.first?.id {
        let job = try setup.store.loadJob(id)
        let form = JobForm(job: job, prompt: try setup.store.loadPrompt(id))
        try draw("form-edit.png", size: tall, formView(form, advanced: true, setup: setup))
        new.repeats = .daily
        new.id = id.rawValue
        try drawRefused("form-new-taken.png", new)
        var edited = form
        edited.name = ""
        try drawRefused("form-edit-name.png", edited)
        edited = form
        edited.timeoutMinutes = "0"
        try drawRefused("form-edit-limit.png", size: tall, edited, advanced: true)
        var awkward = job.settings
        awkward.cwd += " "
        awkward.env["NOTE"] = "First line.\nSecond line."
        awkward.extraArgs = ["--append-system-prompt", ""]
        let kept = JobForm(job: Job(id: id, enabled: true, armedAt: job.armedAt, settings: awkward), prompt: "Summarize the week.")
        try draw("form-edit-kept.png", size: NSSize(width: FormWindow.size.width, height: 1250), formView(kept, advanced: true, setup: setup))
    }
    return pictures
}

/// A menu draws only while it is open, so its items are drawn as a column of controls.
@MainActor
private func menuItems(_ items: some View) -> some View {
    VStack(alignment: .leading, spacing: 6) { items }
        .fixedSize()
        .padding(12)
        .background(Color(nsColor: .windowBackgroundColor))
}

@MainActor
private func formView(_ form: JobForm, advanced: Bool, error: FormError? = nil, setup: AppSetup) -> some View {
    JobFormView(form: form, advanced: advanced, error: error, calendar: setup.calendar) { _ in } cancel: {}
        .background(Color(nsColor: .windowBackgroundColor))
}

@MainActor
private func picture(of view: some View, size: NSSize?, to url: URL) throws {
    let hosting = NSHostingView(rootView: view.environment(\.colorScheme, .light).environment(\.controlActiveState, .key))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .aqua)
    window.contentView = hosting
    if let size {
        // Views that measure themselves change after the first layout, and a fixed size cannot show when they settle.
        for _ in 0..<2 { layOut(hosting, size) }
    } else {
        var settled = false
        for _ in 0..<10 where !settled {
            let size = hosting.fittingSize
            layOut(hosting, size)
            settled = hosting.fittingSize == size
        }
        guard settled else { throw RenderError("\(url.lastPathComponent) did not settle at one size in 10 layouts") }
    }
    try writePNG(hosting.bounds.size, scale: 2, to: url) { hosting.cacheDisplay(in: hosting.bounds, to: $0) }
}

/// The three looks of the icon on a light and on a dark menu bar 24 points tall, each drawn as AppKit draws a template
/// image: its shape in the text colour of the appearance.
@MainActor
private func drawLooks(scale: Int, to url: URL) throws {
    let cell = NSSize(width: 28, height: 24)
    let size = NSSize(width: cell.width * CGFloat(IconLook.allCases.count), height: cell.height * 2)
    try writePNG(size, scale: scale, to: url) { bitmap in
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            throw RenderError("could not draw into the bitmap for \(url.lastPathComponent)")
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        for (row, appearance) in [NSAppearance.Name.darkAqua, .aqua].enumerated() {
            NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
                let bar = NSRect(x: 0, y: CGFloat(row) * cell.height, width: size.width, height: cell.height)
                NSColor.windowBackgroundColor.setFill()
                bar.fill()
                for (column, look) in IconLook.allCases.enumerated() {
                    let image = look.image
                    let frame = NSRect(
                        x: CGFloat(column) * cell.width + (cell.width - image.size.width) / 2,
                        y: bar.minY + (cell.height - image.size.height) / 2,
                        width: image.size.width, height: image.size.height
                    )
                    context.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
                    image.draw(in: frame)
                    NSColor.labelColor.setFill()
                    frame.fill(using: .sourceAtop)
                    context.cgContext.endTransparencyLayer()
                }
            }
        }
    }
}

/// Writes to `url` a PNG of `points` at `scale` pixels to the point, with what `draw` puts in its bitmap.
@MainActor
private func writePNG(_ points: NSSize, scale: Int, to url: URL, draw: (NSBitmapImageRep) throws -> Void) throws {
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(points.width * CGFloat(scale)), pixelsHigh: Int(points.height * CGFloat(scale)),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ) else { throw RenderError("could not make a \(points) bitmap for \(url.lastPathComponent)") }
    bitmap.size = points
    try draw(bitmap)
    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        throw RenderError("could not encode \(url.lastPathComponent)")
    }
    try png.write(to: url)
}

@MainActor
private func layOut(_ view: NSView, _ size: NSSize) {
    view.frame = NSRect(origin: .zero, size: size)
    view.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
}

private struct RenderError: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}
