import ScreenCaptureKit
import SwiftUI

/// A display or window offered in the picker.
struct ShareOption: Identifiable {
    var id: ShareSource { source }
    let source: ShareSource
    let detail: String
    var picture: NSImage?
}

/// "Present a screen or window": pick what to present and, for a window, where people see it.
struct ScreenSharePicker: View {
    @EnvironmentObject private var model: PresenterModel
    @State private var allowed = ScreenRecordingAccess.allowed
    @State private var options: [ShareOption] = []
    @State private var selection: ShareSource?
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("What do you want to present?").font(.system(size: 20, weight: .semibold))
                Text("Your pointer, drawings, camera, captions, notes and timer work over it, with no deck needed.")
                    .font(.system(size: 13)).foregroundStyle(Theme.muted)
            }
            if allowed {
                ScreenShareGrid(options: options, selection: $selection, loading: loading, error: error) { present($0) }
                if let selection { ShareDestination(source: selection) }
            } else {
                permission
            }
            HStack(spacing: 10) {
                if allowed {
                    Button("Refresh") { Task { await load() } }.buttonStyle(PillButtonStyle(kind: .normal, height: 34))
                }
                Spacer()
                Button("Cancel") { model.sharePickerOpen = false }
                    .buttonStyle(PillButtonStyle(kind: .normal, height: 34)).keyboardShortcut(.cancelAction)
                if allowed {
                    Button("Choose") { if let selection { present(selection) } }
                        .buttonStyle(PillButtonStyle(kind: .accent, height: 34)).keyboardShortcut(.defaultAction)
                        .disabled(selection == nil)
                }
            }
        }
        .padding(24)
        .frame(width: 720)
        .background(Theme.panel)
        .foregroundStyle(Theme.text)
        .background(SheetAllowsQuit())
        .task { if allowed { await load() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !allowed { checkAgain() }  // back from System Settings
        }
    }

    private var permission: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Bema needs macOS's Screen Recording permission to show you a live picture of what you present. The picture stays on this Mac, and Bema doesn't record it or capture sound.")
                .font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
            Text("Turn Bema on under Privacy & Security → Screen & System Audio Recording. macOS then asks to quit and reopen Bema.")
                .font(.system(size: 13)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("Allow…") { ScreenRecordingAccess.request() }.buttonStyle(PillButtonStyle(kind: .accent, height: 34))
                Button("Open settings") { ScreenRecordingAccess.openSettings() }.buttonStyle(PillButtonStyle(kind: .normal, height: 34))
                Button("Check again") { checkAgain() }
                    .buttonStyle(PillButtonStyle(kind: .normal, height: 34))
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.ground))
    }

    private func checkAgain() {
        allowed = ScreenRecordingAccess.allowed
        if allowed { Task { await load() } }
    }

    private func present(_ source: ShareSource) {
        model.sharePickerOpen = false
        model.share(source)
    }

    private func load() async {
        loading = true
        error = nil
        defer { loading = false }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            let own = Bundle.main.bundleIdentifier ?? ""
            var targets: [(ShareOption, SCContentFilter, CGSize)] = content.displays.map { d in
                let name = NSScreen.screens.first { $0.displayID == d.displayID }?.localizedName ?? "Display"
                let bema = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
                return (ShareOption(source: .display(id: d.displayID, name: name), detail: "Whole display"),
                        SCContentFilter(display: d, excludingApplications: bema, exceptingWindows: []), d.frame.size)
            }
            for w in content.windows {
                let app = w.owningApplication, title = w.title ?? ""
                guard ShareRules.offers(layer: w.windowLayer, size: w.frame.size, title: title,
                                        bundleID: app?.bundleIdentifier ?? "", ownBundleID: own) else { continue }
                targets.append((ShareOption(source: .window(id: w.windowID, title: title, app: app?.applicationName ?? "",
                                                            bundleID: app?.bundleIdentifier ?? ""), detail: app?.applicationName ?? ""),
                                SCContentFilter(desktopIndependentWindow: w), w.frame.size))
            }
            options = targets.map(\.0)
            if let chosen = selection, !options.contains(where: { $0.source == chosen }) { selection = nil }
            for (option, filter, size) in targets {
                let config = SCStreamConfiguration()
                let pixels = ShareRules.captureSize(points: size, scale: 1, maxWidth: 400)
                config.width = Int(pixels.width); config.height = Int(pixels.height)
                config.showsCursor = false
                guard let cg = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config),
                      let i = options.firstIndex(where: { $0.source == option.source }) else { continue }
                options[i].picture = NSImage(cgImage: cg, size: pixels)
            }
        } catch {
            self.error = "macOS didn't list your screens: \(error.localizedDescription)"
        }
    }
}

/// macOS ignores a quit request while a sheet is open, unless the sheet allows it. Without this, the
/// "Quit & Reopen" that macOS offers after granting Screen Recording does nothing.
struct SheetAllowsQuit: NSViewRepresentable {
    final class Hook: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.preventsApplicationTerminationWhenModal = false
        }
    }
    func makeNSView(context: Context) -> Hook { Hook() }
    func updateNSView(_ view: Hook, context: Context) {}
}

struct ScreenShareGrid: View {
    let options: [ShareOption]
    @Binding var selection: ShareSource?
    var loading = false
    var error: String?
    let open: (ShareSource) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let error { Text(error).font(.system(size: 13)).foregroundStyle(Theme.warnText) }
                if loading && options.isEmpty { ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(40) }
                section("Displays", options.filter { $0.source.isDisplay })
                section("Windows", options.filter { !$0.source.isDisplay })
            }
        }
        .frame(height: 380)
    }

    @ViewBuilder private func section(_ title: String, _ items: [ShareOption]) -> some View {
        if !items.isEmpty {
            CapsLabel(title)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
                ForEach(items) { item in
                    ShareCard(option: item, selected: item.source == selection)
                        .onTapGesture(count: 2) { open(item.source) }
                        .onTapGesture { selection = item.source }
                        .accessibilityAction { selection = item.source }
                }
            }
        }
    }
}

struct ShareCard: View {
    let option: ShareOption
    let selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Theme.raised)
                if let picture = option.picture {
                    Image(nsImage: picture).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 4))
                } else {
                    Image(systemName: option.source.isDisplay ? "display" : "macwindow")
                        .font(.system(size: 26)).foregroundStyle(Theme.muted)
                }
            }
            .frame(height: 104)
            VStack(alignment: .leading, spacing: 2) {
                Text(option.source.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(option.detail).font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(selected ? Theme.selected : Theme.ground))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? Theme.accent : Theme.border, lineWidth: selected ? 2 : 1))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Where people see it. A display is already where it is; a window goes in a window to share, or on a display.
struct ShareDestination: View {
    @EnvironmentObject private var model: PresenterModel
    let source: ShareSource

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if source.isDisplay {
                Text("Bema draws over this display. On a call, share the whole display in Teams, Zoom or Meet.")
            } else {
                if model.screens.count > 1 {
                    HStack(spacing: 8) {
                        Text("People see it").foregroundStyle(Theme.muted)
                        ShareDestinationMenu()
                    }
                }
                Text(model.shareGoesFullScreen
                     ? "The audience display shows this window live, full screen. Keep working in the real window on your own display."
                     : "Bema opens a window with the live picture and your drawings. On a call, share that window (named “Bema · …”), not the original.")
            }
        }
        .font(.system(size: 12)).foregroundStyle(Theme.textSoft)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct ShareDestinationMenu: View {
    @EnvironmentObject private var model: PresenterModel

    var body: some View {
        Menu {
            Button { model.shareFullScreen = false } label: { label("In a window to share", on: !model.shareGoesFullScreen) }
            if model.screens.count > 1 {
                ForEach(model.screens, id: \.localizedName) { screen in
                    Button {
                        model.shareFullScreen = true
                        model.audienceScreenName = screen.localizedName
                    } label: {
                        label("Full screen on \(screen.localizedName)",
                              on: model.shareGoesFullScreen && model.audienceScreen().localizedName == screen.localizedName)
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(model.shareGoesFullScreen ? "Full screen on \(model.audienceScreen().localizedName)" : "In a window to share")
                    .lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.muted)
            }
            .font(.system(size: 12)).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .help("Where people see this window")
    }

    @ViewBuilder private func label(_ text: String, on: Bool) -> some View {
        if on { Label(text, systemImage: "checkmark") } else { Text(text) }
    }
}

/// The welcome screen's way in.
struct PresentScreenCard: View {
    @EnvironmentObject private var model: PresenterModel

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "rectangle.on.rectangle").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.accent)
                .frame(width: 40, height: 40).background(RoundedRectangle(cornerRadius: 10).fill(Theme.warnBg))
            VStack(alignment: .leading, spacing: 3) {
                Text("Present a screen or window").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.textBright)
                Text("A browser, a demo or a whole display, with your notes, pointer tools and timer. No deck needed.")
                    .font(.system(size: 13)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Choose…") { model.sharePickerOpen = true }.buttonStyle(PillButtonStyle(kind: .normal, height: 34)).fixedSize()
        }
        .padding(.horizontal, 24).padding(.vertical, 18)
        .background(RoundedRectangle(cornerRadius: 18).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.border))
    }
}

// MARK: - In the presenter window

/// The left side while presenting a screen: the live picture, with the pointer tools working on it.
struct LiveColumn: View {
    @EnvironmentObject private var model: PresenterModel
    @ObservedObject var capture: ShareCapture

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                CapsLabel(model.phase == .presenting ? "On screen" : "Preview", color: model.phase == .presenting ? Theme.accent : Theme.muted)
                if let source = model.share { PreviewControlToggle(source: source, allowed: model.accessibilityGranted) }
                Spacer()
                Text(hint).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
            }
            ZStack {
                LivePicture(capture: capture)
                AnnotationCanvas()
                switch model.tool.slideInput {
                case .hoverOnly: PointerHoverInput()
                case .full: AnnotationInput()
                }
                PreviewControl(capture: capture)
                CameraBubbleOnPreview()
            }
            .aspectRatio(model.slideAspect, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10)
                .strokeBorder(model.phase == .presenting ? Theme.accent : Theme.borderStrong, lineWidth: model.phase == .presenting ? 2 : 1))
            .overlay(alignment: .top) {
                if let status {
                    Text(status).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(.black.opacity(0.8))).padding(10)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .accessibilityLabel("Live picture of \(model.deckName)")
        }
        .padding(20)
    }

    private var status: String? {
        if model.audience != .normal { return "Audience sees a \(model.audience == .black ? "black" : "white") screen" }
        switch capture.state {
        case .live: return nil
        case .idle: return "Starting the live picture…"
        case .hidden: return "This window is minimised or on another Space, so its picture has stopped"
        case .gone: return model.share?.isDisplay == true ? "This display isn't connected" : "This window was closed"
        case .failed(let why): return why
        }
    }

    private var hint: String {
        if model.phase != .presenting { return "⌘↩ starts presenting" }
        return model.tool == .none ? "L laser · S spotlight · M magnifier · P pen · B black" : "\(model.tool.label) · use it on this picture"
    }
}

/// Notes for a shared screen: typed or pasted here, remembered on this Mac, and read by the prompter.
struct ShareNotesView: View {
    @EnvironmentObject private var model: PresenterModel
    let source: ShareSource
    let fontSize: Double
    @State private var editing = false
    @State private var text = ""

    private var notes: String { model.currentSlide?.notes ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                CapsLabel("Your notes")
                Spacer()
                if editing || notes.isEmpty {
                    Button("Done") { finish() }.buttonStyle(PillButtonStyle(kind: .accent, height: 28))
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(text.isEmpty && notes.isEmpty)
                } else {
                    Button { text = notes; editing = true } label: { Image(systemName: "pencil") }
                        .buttonStyle(IconButtonStyle(tint: Theme.textSoft, size: 28))
                        .help("Edit your notes").accessibilityLabel("Edit notes")
                }
            }
            if editing || notes.isEmpty {
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $text).font(.system(size: max(14, fontSize * 0.7))).scrollContentBackground(.hidden)
                        .accessibilityLabel("Your notes")
                    if text.isEmpty {
                        Text("Type or paste what you want to say. Bema remembers it on this Mac.")
                            .font(.system(size: 14)).foregroundStyle(Theme.dim).padding(.leading, 5).allowsHitTesting(false)
                    }
                }
                .padding(8).frame(minHeight: 240)
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.ground))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.borderStrong))
            } else {
                Text(NoteCues.attributed(notes, fontSize: fontSize))
                    .font(.system(size: fontSize)).lineSpacing(fontSize * 0.3).foregroundStyle(Theme.textBright)
                    .textSelection(.enabled)
                    .multilineTextAlignment(notes.isRightToLeft ? .trailing : .leading)
                    .frame(maxWidth: .infinity, alignment: notes.isRightToLeft ? .topTrailing : .topLeading)
                    .environment(\.layoutDirection, notes.isRightToLeft ? .rightToLeft : .leftToRight)
            }
        }
        // Switching tab or source mid-edit keeps what was typed.
        .onDisappear { if !text.isEmpty { finish() } }
    }

    private func finish() {
        model.setShareNotes(text, for: source)
        editing = false
        text = ""
        // Give the keys back to the pointer tools.
        NSApp.keyWindow?.makeFirstResponder(nil)
    }
}
