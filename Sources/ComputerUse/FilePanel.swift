import AppKit

/// An open or save dialog. macOS draws its contents in a separate process, and an app in the background
/// does not pass its input on. Text goes in through Accessibility, everything else to that process directly.
struct FilePanel {
    /// The dialog itself, and the "Go to Folder" sheet while it is open.
    let main: AXUIElement
    let goTo: AXUIElement?
    /// Another sheet is on top, such as the question whether to replace a file. It has only buttons.
    let asking: Bool
    let app: AXUIElement
    /// The panel service's window for whichever of the two takes input now.
    let service: WindowEntry

    private static let serviceBundle = "com.apple.appkit.xpc.openAndSavePanelService"
    private static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox"]
    private static let listRoles: Set<String> = ["AXOutline", "AXBrowser", "AXList", "AXTable", "AXGrid"]

    /// The dialog that currently takes the window's input, if macOS draws one there.
    static func find(in entry: WindowEntry) -> FilePanel? {
        guard let root = Accessibility.window(entry) else { return nil }
        let chain = [root] + Accessibility.sheets(of: root).map(\.element)
        guard let front = chain.last,
              let index = chain.lastIndex(where: { ["open-panel", "save-panel"].contains(identifier($0)) }) else { return nil }
        let goTo = identifier(front) == "GoToWindow" ? front : nil
        guard let service = service(drawing: front, for: entry.pid) ?? service(drawing: chain[index], for: entry.pid) else { return nil }
        return FilePanel(main: chain[index], goTo: goTo, asking: goTo == nil && index < chain.count - 1,
                         app: AXUIElementCreateApplication(entry.pid), service: service)
    }

    /// The dialog's controls name the window that really contains them.
    private static func service(drawing panel: AXUIElement, for host: pid_t) -> WindowEntry? {
        for child in Accessibility.children(of: panel, limit: 32) {
            guard let id = Accessibility.windowID(of: child), let entry = WindowList.find(id), entry.pid != host,
                  NSRunningApplication(processIdentifier: entry.pid)?.bundleIdentifier == serviceBundle else { continue }
            return entry
        }
        return nil
    }

    private static func identifier(_ element: AXUIElement) -> String {
        Accessibility.attribute(element, kAXIdentifierAttribute) as? String ?? ""
    }

    private static func role(_ element: AXUIElement) -> String {
        Accessibility.attribute(element, kAXRoleAttribute) as? String ?? ""
    }

    static func isPath(_ text: String) -> Bool {
        text.hasPrefix("/") || text == "~" || text.hasPrefix("~/")
    }

    // MARK: Text

    /// Type into a field, or into whatever has focus. A path opens "Go to Folder" unless a field that
    /// takes it literally was chosen.
    @MainActor func type(_ text: String, into chosen: AXUIElement? = nil, on screen: Screen) throws {
        guard !asking else { throw Self.question }
        let focused = focusedElement
        let field = chosen ?? pathField ?? focused.flatMap { Self.textRoles.contains(Self.role($0)) ? $0 : nil }
        if Self.isPath(text), field.map({ ["PathTextField", "saveAsNameTextField"].contains(Self.identifier($0)) }) ?? true {
            let path = try openGoTo(on: screen)
            guard AXUIElementSetAttributeValue(path, kAXValueAttribute as CFString, text as CFString) == .success,
                  Accessibility.wait(for: 0.5, until: { Accessibility.attribute(path, kAXValueAttribute) as? String == text }) else {
                throw Failure("The file dialog did not accept the path. Inspect it again.")
            }
            return
        }
        if let field {
            guard Accessibility.insert(text, into: field, atEnd: chosen != nil) else {
                throw Failure("The file dialog's field did not accept the text. Inspect it again.")
            }
        } else if focused != nil {
            // Typing in the file list selects the matching file.
            try send(.type(text))
        } else {
            throw Self.unfocused
        }
    }

    private static let unfocused = Failure("Nothing in the file dialog has keyboard focus. Type with an element id, "
        + "or type a full path starting with / to go there.")

    private static let question = Failure("The file dialog is asking a question. Press one of its buttons by element id.")

    // MARK: Keys

    enum KeyAction: Equatable { case goTo, selectAll, confirm, cancel, post, unsupported }

    /// Shortcuts and default buttons need an active app, so use what the dialog offers instead.
    static func action(for key: Shortcut, goToOpen: Bool) -> KeyAction {
        switch (key.code, key.flags) {
        case (5, [.maskCommand, .maskShift]): .goTo
        case (0, .maskCommand): .selectAll
        case (36, []): goToOpen ? .post : .confirm
        case (53, []): goToOpen ? .post : .cancel
        case (_, let flags) where flags.contains(.maskCommand) || flags.contains(.maskControl): .unsupported
        default: .post
        }
    }

    @MainActor func press(_ key: Shortcut, on screen: Screen) throws {
        guard !asking else { throw Self.question }
        switch Self.action(for: key, goToOpen: goTo != nil) {
        case .goTo:
            _ = try openGoTo(on: screen)
        case .selectAll:
            guard let field = focusedElement, Self.textRoles.contains(Self.role(field)) else { fallthrough }
            Accessibility.selectAll(field)
        case .unsupported:
            throw Failure("File dialogs ignore this shortcut in the background. Press a control, or type a full path starting with /.")
        case .confirm:
            try pressButton("OKButton", on: screen)
        case .cancel:
            try pressButton("CancelButton", on: screen)
        case .post:
            guard focusedElement != nil else { throw Self.unfocused }
            try send(.key(key))
        }
    }

    @MainActor private func pressButton(_ name: String, on screen: Screen) throws {
        guard let button = descendant(of: main, where: { Self.identifier($0) == name }) else {
            throw Failure("The file dialog has no such button. Inspect it again.")
        }
        guard Accessibility.attribute(button, kAXEnabledAttribute) as? Bool != false else {
            throw Failure("The file dialog's button is disabled. Select a file or enter a name first.")
        }
        let result = AXUIElementPerformAction(button, kAXPressAction as CFString)
        if result == .success || result == .cannotComplete { return }
        // The press can report a failure although it closed the dialog or made it ask a question.
        guard Accessibility.wait(for: 0.5, until: {
            guard let live = try? screen.liveTarget(anySize: true), let panel = Self.find(in: live) else { return true }
            return panel.asking
        }) else {
            throw Failure("The file dialog did not accept the press. Inspect it again.")
        }
    }

    // MARK: Go to Folder

    private var pathField: AXUIElement? {
        goTo.flatMap { descendant(of: $0) { Self.identifier($0) == "PathTextField" } }
    }

    /// Typing a slash opens the sheet, as it does for a person, when the file list or a fully selected name has focus.
    @MainActor private func openGoTo(on screen: Screen) throws -> AXUIElement {
        if let pathField { return pathField }
        let name = nameField
        guard let start = name ?? fileList else {
            throw Failure("The file dialog shows no file list. Inspect it again.")
        }
        try focus(start)
        if let name { Accessibility.selectAll(name) }
        try send(.type("/"))
        var field: AXUIElement?
        guard Accessibility.wait(for: 1.5, until: {
            field = (try? screen.liveTarget(anySize: true)).flatMap(Self.find)?.pathField
            return field != nil
        }), let field else {
            throw Failure("The file dialog did not open Go to Folder. Inspect it again.")
        }
        // Text typed next replaces the slash, as after Command-Shift-G.
        Accessibility.selectAll(field)
        return field
    }

    private var nameField: AXUIElement? {
        descendant(of: main) { Self.identifier($0) == "saveAsNameTextField" }
    }

    /// The largest list. The sidebar is one too.
    private var fileList: AXUIElement? {
        func area(_ element: AXUIElement) -> CGFloat {
            Accessibility.bounds(of: element).map { $0.width * $0.height } ?? 0
        }
        return descendants(of: main) { Self.listRoles.contains(Self.role($0)) }.max { area($0) < area($1) }
    }

    // MARK: Focus and events

    private var focusedElement: AXUIElement? {
        guard let focus = Accessibility.attribute(app, kAXFocusedUIElementAttribute),
              CFGetTypeID(focus) == AXUIElementGetTypeID() else { return nil }
        return (focus as! AXUIElement)
    }

    /// A dialog opened in the background accepts no focus until its first click. That click makes the app
    /// activate itself, so return the foreground as soon as it does.
    @MainActor private func focus(_ element: AXUIElement) throws {
        let hasFocus = { Accessibility.attribute(element, kAXFocusedAttribute) as? Bool == true }
        if focusedElement != nil, hasFocus() { return }
        AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        if Accessibility.wait(for: 0.2, until: { focusedElement != nil && hasFocus() }) { return }

        guard let rect = Accessibility.bounds(of: element)?.intersection(service.bounds), !rect.isEmpty else {
            throw Self.unfocused
        }
        let foreground = Foreground()
        let host = Accessibility.pid(of: app)
        let active = { NSWorkspace.shared.frontmostApplication?.processIdentifier == host }
        let wasActive = active()
        try send(.click(CGPoint(x: rect.midX, y: rect.midY), right: false, count: 1))
        // The activation can arrive after the focus. Undoing it later would close a sheet opened meanwhile.
        _ = Accessibility.wait(for: 0.8) { focusedElement != nil && active() }
        if !wasActive {
            foreground.giveBack(from: host)
            _ = Accessibility.wait(for: 0.5) { !active() }
            foreground.settle(0.2, target: host)
        }
        // Clicking a list can focus one of its columns or rows instead of the list itself.
        let focused = Accessibility.wait(for: 0.3) { focusedElement != nil }
        guard focused else { throw Self.unfocused }
    }

    /// Whether a gesture lands on the dialog rather than on the window behind it.
    func contains(_ input: Input) -> Bool {
        let points = input.points
        return !points.isEmpty && points.allSatisfy(service.bounds.contains)
    }

    /// The first click in an unfocused dialog only focuses it, so send that one separately.
    @MainActor func point(_ input: Input) throws {
        if case .click = input, focusedElement == nil, goTo == nil, !asking, let start = nameField ?? fileList { try focus(start) }
        try send(input)
    }

    /// Post to the panel service. Points are where the dialog is now.
    @MainActor func send(_ input: Input) throws {
        let events = try input.events(for: service)
        try Input.requireAccess()
        for (event, delay) in events {
            event.postToPid(service.pid)
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        }
    }

    private func descendant(of root: AXUIElement, where matches: (AXUIElement) -> Bool) -> AXUIElement? {
        descendants(of: root, limit: 1, where: matches).first
    }

    /// Bounded, because a file list can have thousands of rows. Rows never contain what is searched here.
    private func descendants(of root: AXUIElement, limit: Int = 12, where matches: (AXUIElement) -> Bool) -> [AXUIElement] {
        let deadline = ContinuousClock.now + .milliseconds(600)
        var queue = [root]
        var found: [AXUIElement] = []
        var index = 0
        while index < queue.count, index < 300, found.count < limit, ContinuousClock.now < deadline {
            let node = queue[index]
            index += 1
            if matches(node) { found.append(node) }
            if !Self.listRoles.contains(Self.role(node)) { queue.append(contentsOf: Accessibility.children(of: node, limit: 32)) }
        }
        return found
    }
}
