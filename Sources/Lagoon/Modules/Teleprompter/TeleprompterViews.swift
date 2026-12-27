import SwiftUI

extension Notification.Name {
    /// Posted with a `SettingsPane` raw value as the object: opens Settings
    /// on that pane.
    static let lagoonShowSettingsPane = Notification.Name("LagoonShowSettingsPane")
}

/// The Teleprompter tab. The script scrolls up just under the camera, so
/// your eyes stay close to the lens while you read; the controls sit
/// underneath and dim while it plays.
struct TeleprompterTabView: View {
    @ObservedObject var service: TeleprompterService
    @ObservedObject private var prefs = Preferences.shared
    let layout: IslandLayout
    @Environment(\.islandHovering) private var hovering

    /// `@State` is a macro, unavailable with the Command Line Tools.
    private let dragBase = State<CGFloat?>(initialValue: nil)
    private let clearArmed = State(initialValue: false)

    var body: some View {
        if service.editing {
            editor
                .padding(.top, layout.expandedContentTop)
        } else if service.hasScript {
            VStack(spacing: 10) {
                reader
                controls
            }
            .overlay(alignment: .top) { band }
        } else {
            empty
                .padding(.top, layout.expandedContentTop)
        }
    }

    // MARK: Reading

    private var reader: some View {
        let text = Self.render(prefs.teleprompterScript, size: prefs.teleprompterTextSize)
        return GeometryReader { geo in
            TimelineView(.animation(paused: !service.playing)) { ctx in
                script(text)
                    .frame(width: geo.size.width)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                        service.setContentHeight($0)
                    }
                    .offset(y: -service.offset(at: ctx.date))
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
            .clipped()
        }
        // Lines fade in at the bottom and out under the camera.
        .mask(
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: 0.08),
                .init(color: .black, location: 0.7),
                .init(color: .clear, location: 1),
            ], startPoint: .top, endPoint: .bottom)
        )
        .overlay { if let n = service.countdown { countdown(n) } }
        .contentShape(Rectangle())
        // Drag to move through the script, back to reread or ahead.
        .gesture(
            DragGesture(minimumDistance: 4)
                .onChanged { v in
                    let last = dragBase.wrappedValue ?? 0
                    service.nudge(by: last - v.translation.height)
                    dragBase.wrappedValue = v.translation.height
                }
                .onEnded { _ in dragBase.wrappedValue = nil }
        )
        .onTapGesture(count: 2) { service.togglePlay() }
        .padding(.top, layout.expandedContentTop)
    }

    private func script(_ text: AttributedString) -> some View {
        Text(text)
            .tracking(prefs.teleprompterTextSize > 24 ? -0.3 : 0)
            .lineSpacing(prefs.teleprompterTextSize * 0.22)
            .multilineTextAlignment(.center)
            .foregroundStyle(.white)
            .opacity(service.countdown == nil ? 1 : 0.25)
            .padding(.top, 6)
            .padding(.bottom, 8)
    }

    // MARK: Markdown

    /// The script set for reading. Block Markdown is read line by line
    /// (# headings, - lists, > dimmed lines for stage directions, --- a
    /// break); inline **bold**, *italic*, `code` and links within a line.
    static func render(_ markdown: String, size: CGFloat) -> AttributedString {
        var out = AttributedString()
        let lines = markdown.components(separatedBy: .newlines)
        for (i, raw) in lines.enumerated() {
            var line = raw.trimmingCharacters(in: .whitespaces)
            var scale: CGFloat = 1
            var weight: Font.Weight = .medium
            var italic = false
            var dim = false
            if let level = headingLevel(line) {
                line = String(line.dropFirst(level + 1))
                scale = level == 1 ? 1.3 : level == 2 ? 1.18 : 1.08
                weight = .bold
            } else if line.hasPrefix("> ") || line == ">" {
                line = String(line.dropFirst(min(2, line.count)))
                italic = true
                dim = true
            } else if ["- ", "* ", "+ "].contains(where: line.hasPrefix) {
                line = "•  " + line.dropFirst(2)
            } else if line.count >= 3, line.allSatisfy({ "-*_".contains($0) }) {
                line = "· · ·"
                dim = true
            }
            var a = (try? AttributedString(markdown: line, options: .init(
                interpretedSyntax: .inlineOnlyPreservingWhitespace,
                failurePolicy: .returnPartiallyParsedIfPossible))) ?? AttributedString(line)
            for run in a.runs {
                let intent = run.inlinePresentationIntent ?? []
                var font = Font.system(size: size * scale,
                                       weight: intent.contains(.stronglyEmphasized) ? .heavy : weight,
                                       design: intent.contains(.code) ? .monospaced : .rounded)
                if italic || intent.contains(.emphasized) { font = font.italic() }
                a[run.range].font = font
                if intent.contains(.strikethrough) { a[run.range].strikethroughStyle = .single }
                if run.link != nil { a[run.range].underlineStyle = .single }
                a[run.range].link = nil
                if dim { a[run.range].foregroundColor = .white.opacity(0.55) }
            }
            out += a
            if i < lines.count - 1 { out += AttributedString("\n") }
        }
        return out
    }

    private static func headingLevel(_ line: String) -> Int? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return hashes
    }

    private func countdown(_ n: Int) -> some View {
        Text("\(n)")
            .font(.system(size: 44, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white)
            .contentTransition(.numericText(countsDown: true))
            .transition(.opacity.combined(with: .scale(scale: 0.8)))
    }

    /// Beside the camera: the reading speed on the left, how far through
    /// on the right.
    private var band: some View {
        HStack {
            Text("\(Int(prefs.teleprompterSpeed)) wpm")
                .contentTransition(.numericText())
            Spacer(minLength: 0)
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                Text(remaining(at: ctx.date))
                    .contentTransition(.numericText(countsDown: true))
            }
        }
        .font(.system(size: 11, weight: .medium))
        .monospacedDigit()
        .foregroundStyle(.white.opacity(0.5))
        .frame(height: layout.notch.height)
        .padding(.horizontal, 4)
        .animation(Motion.small, value: prefs.teleprompterSpeed)
    }

    private func remaining(at date: Date) -> String {
        let words = TeleprompterService.wordCount(prefs.teleprompterScript)
        let total = Double(words) / max(1, prefs.teleprompterSpeed) * 60
        let done = service.progress(at: date)
        let left = Int((total * (1 - done)).rounded())
        return left >= 60 ? "\(left / 60):\(String(format: "%02d", left % 60)) left" : "\(left)s left"
    }

    // MARK: Controls

    private var controls: some View {
        HStack(spacing: 8) {
            PrompterButton(symbol: service.playing || service.countdown != nil ? "pause.fill" : "play.fill",
                           help: service.playing ? "Pause" : "Play", prominent: true,
                           action: service.togglePlay)
            PrompterButton(symbol: "arrow.counterclockwise", help: "Back to the Start",
                           action: service.restart)
                .disabled(service.atStart && !service.playing)
            PrompterButton(symbol: "tortoise.fill", help: "Slower") { service.changeSpeed(by: -10) }
            PrompterButton(symbol: "hare.fill", help: "Faster") { service.changeSpeed(by: 10) }
            Menu {
                Button("Edit Script") { service.startEditing() }
                Button("Paste Script from Clipboard") { service.paste() }
                Divider()
                Button("Open in Settings…") { openPane() }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 28)
                    .background(Capsule().fill(.white.opacity(0.12)))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            Spacer(minLength: 0)
            clearButton
        }
        // While reading, the controls step back unless the pointer is near.
        .opacity(service.playing && !hovering ? 0.35 : 1)
        .animation(Motion.small, value: service.playing)
        .animation(Motion.small, value: hovering)
    }

    /// Trash, then a red "Clear" to confirm: one stray click doesn't lose
    /// the script. Unconfirmed, it turns back after a few seconds.
    private var clearButton: some View {
        let armed = clearArmed.wrappedValue
        return Button {
            if armed {
                Haptics.tap()
                clearArmed.wrappedValue = false
                service.clear()
            } else {
                withAnimation(Motion.small) { clearArmed.wrappedValue = true }
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(3))
                    withAnimation(Motion.small) { clearArmed.wrappedValue = false }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "trash")
                    .font(.system(size: 12, weight: .semibold))
                if armed {
                    Text("Clear")
                        .font(.system(size: 12, weight: .semibold))
                        .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .leading)))
                }
            }
            .foregroundStyle(armed ? .white : .white.opacity(0.85))
            .padding(.horizontal, armed ? 12 : 0)
            .frame(minWidth: 32, minHeight: 28)
            .background(Capsule().fill(armed ? AnyShapeStyle(Color.red) : AnyShapeStyle(.white.opacity(0.12))))
        }
        .buttonStyle(IslandButtonStyle())
        .help(armed ? "Click again to clear the script" : "Clear Script")
    }

    private var empty: some View {
        HStack(spacing: 14) {
            Image(systemName: "text.alignleft")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.purple)
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color.purple.opacity(0.18)))
            VStack(alignment: .leading, spacing: 2) {
                Text("Teleprompter")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
                Text("Add a script to read just under the camera.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            VStack(spacing: 6) {
                PrompterPill(title: "Paste", symbol: "doc.on.clipboard", filled: true, action: service.paste)
                PrompterPill(title: "Write", symbol: "square.and.pencil", action: service.startEditing)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    // MARK: Writing

    private var editor: some View {
        VStack(spacing: 8) {
            ScriptEditor(text: $prefs.teleprompterScript,
                         focusToken: service.focusToken,
                         onDone: service.endEditing,
                         onMouseDown: service.focusForTyping)
                .padding(.vertical, 6)
                .padding(.horizontal, 4)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.white.opacity(0.08)))
            HStack(spacing: 8) {
                Text("⌘B bold  ⌘I italic  ⌘E code  # heading  - list  > note")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.45))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Text("\(TeleprompterService.wordCount(prefs.teleprompterScript)) words")
                    .font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.45))
                PrompterPill(title: "Done", symbol: "checkmark", filled: true, compact: true,
                             action: service.endEditing)
            }
        }
    }

    private func openPane() {
        NotificationCenter.default.post(name: .lagoonShowSettingsPane,
                                        object: SettingsPane.teleprompter.rawValue)
    }
}

private struct PrompterButton: View {
    let symbol: String
    let help: String
    var prominent = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button {
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: prominent ? 14 : 12, weight: .semibold))
                .foregroundStyle(prominent ? .black : .white)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: prominent ? 44 : 32, height: 28)
                .background(Capsule().fill(prominent ? AnyShapeStyle(.white) : AnyShapeStyle(.white.opacity(0.12))))
                .opacity(enabled ? 1 : 0.4)
        }
        .buttonStyle(IslandButtonStyle())
        .help(help)
    }
}

private struct PrompterPill: View {
    let title: String
    let symbol: String
    var filled = false
    var compact = false
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Label(title, systemImage: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(filled ? .black : .white)
                .padding(.horizontal, 12)
                .frame(minWidth: compact ? 0 : 88, minHeight: 26)
                .background(Capsule().fill(filled ? AnyShapeStyle(.white) : AnyShapeStyle(.white.opacity(0.12))))
        }
        .buttonStyle(IslandButtonStyle())
    }
}

/// Multi-line plain-text editor for the island (a panel that only takes the
/// keyboard on demand). Escape or ⌘Return finishes.
private struct ScriptEditor: NSViewRepresentable {
    @Binding var text: String
    let focusToken: Int
    let onDone: () -> Void
    let onMouseDown: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder

        let view = IslandTextView()
        view.onMouseDown = onMouseDown
        view.delegate = context.coordinator
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.font = .systemFont(ofSize: 13, weight: .regular)
        view.textColor = .white
        view.insertionPointColor = .white
        view.textContainerInset = NSSize(width: 6, height: 4)
        // Markdown needs its quotes and dashes as typed.
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.selectedTextAttributes = [.backgroundColor: NSColor.white.withAlphaComponent(0.25)]
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.string = text
        scroll.documentView = view
        context.coordinator.lastToken = focusToken
        view.focusWhenPossible()
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = scroll.documentView as? IslandTextView else { return }
        if view.string != text { view.string = text }
        if context.coordinator.lastToken != focusToken {
            context.coordinator.lastToken = focusToken
            view.focusWhenPossible()
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ScriptEditor
        var lastToken = 0

        init(_ parent: ScriptEditor) { self.parent = parent }

        func textDidChange(_ note: Notification) {
            guard let v = note.object as? NSTextView else { return }
            let value = v.string
            MainActor.assumeIsolated { parent.text = value }
        }

        func textView(_ textView: NSTextView, doCommandBy sel: Selector) -> Bool {
            MainActor.assumeIsolated {
                switch sel {
                case #selector(NSResponder.cancelOperation(_:)): parent.onDone(); return true
                case #selector(NSResponder.insertNewline(_:))
                    where NSApp.currentEvent?.modifierFlags.contains(.command) == true:
                    parent.onDone(); return true
                default: return false
                }
            }
        }
    }
}

private final class IslandTextView: NSTextView {
    var onMouseDown: (() -> Void)?
    private var pendingFocus = false

    override func mouseDown(with event: NSEvent) {
        if (window as? IslandPanel)?.hasKeyboard != true { onMouseDown?() }
        super.mouseDown(with: event)
    }

    // MARK: Shortcuts

    /// Lagoon has no Edit menu, so the usual ⌘ keys are handled here, plus
    /// Markdown formatting: ⌘B bold, ⌘I italic, ⇧⌘X strikethrough, ⌘E code.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        switch (flags, key) {
        case ([.command], "b"): toggle("**")
        case ([.command], "i"): toggle("*")
        case ([.command, .shift], "x"): toggle("~~")
        case ([.command], "e"): toggle("`")
        case ([.command], "a"): selectAll(nil)
        case ([.command], "c"): copy(nil)
        case ([.command], "x"): cut(nil)
        case ([.command], "v"): pasteAsPlainText(nil)
        case ([.command], "z"): undoManager?.undo()
        case ([.command, .shift], "z"): undoManager?.redo()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    /// Wraps the selection in `mark`, or unwraps it if it's already wrapped
    /// (marks inside the selection or just around it). With nothing
    /// selected, the marks go in with the cursor between them.
    private func toggle(_ mark: String) {
        let ns = string as NSString
        let sel = selectedRange()
        let m = (mark as NSString).length
        let selected = ns.substring(with: sel)

        // **word** selected, marks included.
        if sel.length >= 2 * m, selected.hasPrefix(mark), selected.hasSuffix(mark),
           !isOtherMark(mark, in: selected) {
            let inner = String(selected.dropFirst(mark.count).dropLast(mark.count))
            replace(sel, with: inner, select: NSRange(location: sel.location, length: (inner as NSString).length))
            return
        }
        // word selected inside **…**.
        if sel.location >= m, NSMaxRange(sel) + m <= ns.length,
           ns.substring(with: NSRange(location: sel.location - m, length: m)) == mark,
           ns.substring(with: NSRange(location: NSMaxRange(sel), length: m)) == mark,
           !isOtherMark(mark, around: sel, in: ns) {
            let outer = NSRange(location: sel.location - m, length: sel.length + 2 * m)
            replace(outer, with: selected, select: NSRange(location: sel.location - m, length: sel.length))
            return
        }
        replace(sel, with: mark + selected + mark,
                select: NSRange(location: sel.location + m, length: sel.length))
    }

    /// `*` alone mustn't eat half of a `**`: italic marks next to another
    /// `*` belong to bold.
    private func isOtherMark(_ mark: String, in text: String) -> Bool {
        mark == "*" && text.hasPrefix("**") && !text.hasPrefix("***")
    }

    private func isOtherMark(_ mark: String, around sel: NSRange, in ns: NSString) -> Bool {
        guard mark == "*", sel.location >= 2, NSMaxRange(sel) + 2 <= ns.length else { return false }
        let before = ns.substring(with: NSRange(location: sel.location - 2, length: 2))
        let after = ns.substring(with: NSRange(location: NSMaxRange(sel), length: 2))
        let bold = before == "**" && after == "**"
        let both = sel.location >= 3 && ns.substring(with: NSRange(location: sel.location - 3, length: 3)) == "***"
        return bold && !both
    }

    private func replace(_ range: NSRange, with text: String, select: NSRange) {
        guard shouldChangeText(in: range, replacementString: text) else { return }
        replaceCharacters(in: range, with: text)
        didChangeText()
        setSelectedRange(select)
    }

    func focusWhenPossible() {
        pendingFocus = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.applyFocus() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if pendingFocus { DispatchQueue.main.async { [weak self] in self?.applyFocus() } }
    }

    private func applyFocus() {
        guard pendingFocus, let window else { return }
        pendingFocus = false
        window.makeFirstResponder(self)
        setSelectedRange(NSRange(location: (string as NSString).length, length: 0))
    }
}
