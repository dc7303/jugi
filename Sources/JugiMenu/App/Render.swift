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
    // The menu of the first running row, and the row while Stop run waits for the run to end. Render stops nothing.
    if let row = model.snapshot.rows.first(where: { $0.actions.contains(.stopRun) }) {
        try draw("menu-row-running.png", menuItems(RowMenu(row: row, model: model)))
        model.stopping = [row.id]
        model.reload()
        if let stopping = model.snapshot.rows.first(where: { $0.id == row.id && $0.line == "Stopping…" }) {
            try draw("row-stopping.png", RowView(row: stopping, model: model).frame(width: PanelView.width).background(Color(nsColor: .windowBackgroundColor)))
        }
        model.stopping = []
        model.reload()
    }
    // The items of Move to in the menu of the first row under a heading.
    if let row = model.snapshot.groups.flatMap(\.rows).first {
        try draw("menu-move-to.png", menuItems(MoveToItems(targets: model.snapshot.moveTargets(of: row.id), model: model)))
    }
    if let group = model.snapshot.groups.first {
        try draw("menu-heading.png", menuItems(HeadingMenu(group: group, model: model)))
        // While the person types the heading's name in place, after Rename Heading.
        model.renaming = group.id
        try draw("panel-renaming.png", PanelView(model: model).background(Color(nsColor: .windowBackgroundColor)))
        model.renaming = nil
        // The form that the heading's + opens.
        try draw("form-new-heading.png", size: FormWindow.size, formView(JobForm(headings: model.snapshot.arrangement.headings, under: group.id), advanced: false, setup: setup))
        // While the person drags the last row above the headings to right under the first heading.
        if let row = model.snapshot.loose.last {
            let url = folder.appending(component: "panel-dragging.png")
            try drawDrag(of: row, under: group, in: PanelView(model: model).background(Color(nsColor: .windowBackgroundColor)), to: url)
            pictures.append(url)
        }
    }
    // What Delete Heading asks under the first heading that holds a job.
    if let group = model.snapshot.groups.first(where: { model.snapshot.deleteQuestion(for: $0.id) != nil }) {
        model.deleteHeading(group.id)
        try draw("panel-delete-heading.png", PanelView(model: model).background(Color(nsColor: .windowBackgroundColor)))
        model.confirmingDelete = nil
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
    // Each row whose last run went wrong, with the box that a failure or a time-out opens by itself, and otherwise after
    // Show what went wrong.
    for row in model.snapshot.rows where row.lastRun != nil {
        if row.lastRun?.isOpen == false { model.perform(.showWhatWentWrong, on: row) }
        guard let open = model.snapshot.rows.first(where: { $0.id == row.id }), open.lastRun?.isOpen == true else {
            throw RenderError("\(row.id): Show what went wrong did not open the box")
        }
        try draw("row-last-run-\(row.id).png", RowView(row: open, model: model).frame(width: PanelView.width).background(Color(nsColor: .windowBackgroundColor)))
    }
    try draw("form-new.png", size: FormWindow.size, formView(JobForm(headings: model.snapshot.arrangement.headings), advanced: false, setup: setup))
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
    try Stage(view, size: size, for: url).draw(to: url)
}

/// A view laid out in a window that never shows.
@MainActor
private struct Stage {
    let view: NSView
    private let window: NSWindow

    init(_ view: some View, size: NSSize?, for url: URL) throws {
        let hosting = NSHostingView(rootView: view.environment(\.colorScheme, .light).environment(\.controlActiveState, .key))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = hosting
        self.view = hosting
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
    }

    func draw(to url: URL) throws {
        try writePNG(view.bounds.size, scale: 2, to: url) { view.cacheDisplay(in: view.bounds, to: $0) }
    }
}

/// Draws `panel` while the person drags `row` to right under the heading of `group`. It presses and moves on the list
/// as the mouse does, and lets go outside the list, which changes nothing.
@MainActor
private func drawDrag(of row: Row, under group: RowGroup, in panel: some View, to url: URL) throws {
    let stage = try Stage(panel, size: nil, for: url)
    guard let surface = stage.view.descendant(DragSurface.Surface.self) else {
        throw RenderError("\(url.lastPathComponent): the panel has no list to drag in")
    }
    let heights = stride(from: 1, to: Double(surface.bounds.height), by: 2)
    guard let from = heights.first(where: { surface.owner?.grab($0) == .job(row.id) }),
          let to = heights.reversed().first(where: { surface.owner?.grab($0) == .heading(group.id) })
    else { throw RenderError("\(url.lastPathComponent): a press on the list grabs neither \(row.id) nor the heading \(group.name)") }
    func mouse(_ type: NSEvent.EventType, at height: Double) throws -> NSEvent {
        let location = surface.convert(NSPoint(x: surface.bounds.midX, y: height), to: nil)
        guard let event = NSEvent.mouseEvent(
            with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: surface.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ) else { throw RenderError("\(url.lastPathComponent): could not make a mouse event") }
        return event
    }
    surface.mouseDown(with: try mouse(.leftMouseDown, at: from))
    surface.mouseDragged(with: try mouse(.leftMouseDragged, at: to))
    layOut(stage.view, stage.view.frame.size)
    try stage.draw(to: url)
    surface.mouseUp(with: try mouse(.leftMouseUp, at: -100))
}

extension NSView {
    fileprivate func descendant<View: NSView>(_ type: View.Type) -> View? {
        for subview in subviews {
            if let found = subview as? View ?? subview.descendant(type) { return found }
        }
        return nil
    }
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
