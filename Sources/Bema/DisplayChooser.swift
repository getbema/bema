import AppKit
import SwiftUI

/// Which display the audience sees. Pure, so the choice can be tested without real displays.
enum AudienceDisplay {
    /// The saved display if it's connected; otherwise a display other than the one showing Bema's window;
    /// otherwise the first.
    static func choose(saved: String, displays: [String], presenter: String?) -> String? {
        if displays.contains(saved) { return saved }
        return displays.first { $0 != presenter } ?? displays.first
    }

    /// Ask before the show only when there's a real choice and the person hasn't turned asking off.
    static func shouldAsk(enabled: Bool, displayCount: Int) -> Bool {
        enabled && displayCount > 1
    }

    /// Where Bema's window goes when the slides are put on the display it's on: another display, so the
    /// slides can be full screen (PowerPoint's Swap Displays). Nil when it needn't move or has nowhere to go.
    static func displayForPresenter(audience: String, presenter: String?, displays: [String]) -> String? {
        guard let presenter, presenter == audience else { return nil }
        return displays.first { $0 != audience }
    }

    /// Bema's window placed on another display: the same size and relative position where it fits,
    /// filling the display if it filled the old one.
    static func movedFrame(_ window: CGRect, from old: CGRect, to new: CGRect) -> CGRect {
        let filled = window.width >= old.width - 2 && window.height >= old.height - 2
        if filled || old.width <= 0 || old.height <= 0 { return new }
        let width = min(window.width, new.width), height = min(window.height, new.height)
        let fx = (window.minX - old.minX) / max(old.width - window.width, 1)
        let fy = (window.minY - old.minY) / max(old.height - window.height, 1)
        let x = new.minX + max(0, min(1, fx)) * (new.width - width)
        let y = new.minY + max(0, min(1, fy)) * (new.height - height)
        return CGRect(x: x.rounded(), y: y.rounded(), width: width, height: height)
    }

    /// Notices about where the slides went. They describe the displays at one moment, so each is
    /// replaced (or cleared) when the show starts again or a display comes or goes.
    static let oneDisplayNotice = "Only one display is connected, so the slideshow is in a window for rehearsal."
    static let sameDisplayNotice = "The slides are on the same display as Bema, so the slideshow is in a window. Choose another display in “Slides on” and restart the show for full screen."
    static let displayAddedNotice = "Another display is connected. End and restart the show to put the slides on it full screen."
    /// Mirrored displays reach apps as one screen, so "only one display" would be wrong: say what to change.
    static let mirroredNotice = "Your displays are mirrored, so macOS shows them as one and the slideshow is in a window. In Displays settings, set the other display to Extended display, then end and restart the show."
    static let notices: Set<String> = [oneDisplayNotice, sameDisplayNotice, displayAddedNotice, mirroredNotice]

    /// The display notice after a show starts: nil when the slides went full screen on their own display.
    static func noticeAfterStart(fullScreen: Bool, displayCount: Int, mirrored: Bool = false) -> String? {
        if fullScreen { return nil }
        if displayCount > 1 { return sameDisplayNotice }
        return mirrored ? mirroredNotice : oneDisplayNotice
    }

    /// The notice to show after the connected displays change, given the one showing now.
    /// Only display notices are touched; any other notice stays.
    static func noticeAfterDisplaysChanged(current: String?, displayCount: Int, rehearsingInWindow: Bool,
                                           mirrored: Bool = false) -> String? {
        guard let current, notices.contains(current) else { return current }
        if displayCount <= 1 { return rehearsingInWindow ? (mirrored ? mirroredNotice : oneDisplayNotice) : nil }
        return rehearsingInWindow ? displayAddedNotice : nil
    }

    /// The setup line under the audience display picker.
    static func setupHint(displayCount: Int, mirrored: Bool) -> String {
        if displayCount > 1 { return "Slides open full screen on this display" }
        return mirrored ? "Displays are mirrored: slides open in a window. Set the other display to Extended display for full screen"
                        : "One display connected: slides open in a window for rehearsal"
    }
}

/// Whether macOS is mirroring displays: then several displays are connected but apps see one screen.
enum DisplayMirroring {
    static func isOn() -> Bool {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 1 else { return false }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return false }
        return ids.prefix(Int(count)).contains {
            CGDisplayIsInMirrorSet($0) != 0 || CGDisplayIsInHWMirrorSet($0) != 0 || CGDisplayMirrorsDisplay($0) != kCGNullDirectDisplay
        }
    }

    /// Opens System Settings at Displays, where mirroring is turned off.
    static func openDisplaySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// A display as the chooser shows it.
struct DisplayOption: Identifiable, Equatable {
    var id: String { name }
    let name: String
    let width: Int
    let height: Int
    let builtIn: Bool
    /// Bema's own window is on this display.
    let hasBema: Bool

    @MainActor static func current(presenter: NSScreen?) -> [DisplayOption] {
        NSScreen.screens.map { screen in
            let number = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
            return DisplayOption(name: screen.localizedName,
                                 width: Int(screen.frame.width), height: Int(screen.frame.height),
                                 builtIn: CGDisplayIsBuiltin(number) != 0,
                                 hasBema: screen == presenter)
        }
    }
}

/// Asked when the presenter starts the show with more than one display connected: where the slides go.
/// The usual display is already selected, so Return starts the show.
struct DisplayChooser: View {
    let options: [DisplayOption]
    @Binding var selection: String
    @Binding var askEachTime: Bool
    let start: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Where should the slides go?").font(.system(size: 20, weight: .semibold))
                Text("The audience sees the slideshow on this display. Your notes and the timer stay with Bema.")
                    .font(.system(size: 13)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 12) {
                ForEach(options) { option in
                    DisplayCard(option: option, selected: option.name == selection)
                        .onTapGesture(count: 2) { selection = option.name; start() }
                        .onTapGesture { selection = option.name }
                }
            }

            if options.first(where: { $0.name == selection })?.hasBema == true,
               let other = AudienceDisplay.displayForPresenter(audience: selection, presenter: selection, displays: options.map(\.name)) {
                Label("Bema moves to \(other), and the slides go full screen here.", systemImage: "arrow.left.arrow.right")
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Toggle("Ask every time", isOn: $askEachTime)
                    .toggleStyle(.checkbox).font(.system(size: 12)).foregroundStyle(Theme.muted)
                    .help("Turn off to start on this display straight away. Change it later from “Slides on” in the top bar.")
                Spacer()
                Button("Cancel", action: cancel)
                    .buttonStyle(PillButtonStyle(kind: .normal, height: 34))
                    .keyboardShortcut(.cancelAction)
                Button(action: start) {
                    Label("Start slideshow", systemImage: "play.fill").fixedSize()
                }
                .buttonStyle(PillButtonStyle(kind: .accent, height: 34))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: max(480, CGFloat(options.count) * 202 + 48))
        .background(Theme.panel)
        .foregroundStyle(Theme.text)
    }
}

private struct DisplayCard: View {
    let option: DisplayOption
    let selected: Bool

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                // The display's shape, so a projector (4:3) and a TV (16:9) look different.
                let ratio = option.height > 0 ? CGFloat(option.width) / CGFloat(option.height) : 16 / 9
                RoundedRectangle(cornerRadius: 6)
                    .fill(selected ? Theme.accent.opacity(0.22) : Theme.raised)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? Theme.accent : Theme.borderStrong, lineWidth: selected ? 2 : 1))
                    .aspectRatio(ratio, contentMode: .fit)
                    .frame(maxWidth: 128, maxHeight: 76)
                Image(systemName: option.builtIn ? "laptopcomputer" : "display")
                    .font(.system(size: 22)).foregroundStyle(selected ? Theme.accent : Theme.muted)
            }
            .frame(height: 80)
            VStack(spacing: 4) {
                Text(option.name).font(.system(size: 13, weight: .semibold))
                    .multilineTextAlignment(.center).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Text(verbatim: "\(option.width) × \(option.height)")
                    .font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1)
                Text(option.hasBema ? "Bema is here" : " ")
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.muted)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(option.hasBema ? Theme.raised : .clear))
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(12)
        .frame(width: 190)
        .background(RoundedRectangle(cornerRadius: 12).fill(selected ? Theme.selected : Theme.ground))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? Theme.accent : Theme.border, lineWidth: selected ? 2 : 1))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityLabel(option.hasBema ? "\(option.name), Bema is here" : option.name)
    }
}

/// The chooser as a sheet on the presenter window, starting on the usual display.
struct DisplayChooserSheet: View {
    @EnvironmentObject private var model: PresenterModel
    @State private var selection = ""
    @State private var options: [DisplayOption] = []

    var body: some View {
        DisplayChooser(options: options, selection: $selection, askEachTime: $model.askForDisplay,
                       start: {
                           model.audienceScreenName = selection
                           model.startShow()
                       },
                       cancel: { model.displayChooserOpen = false })
            .onAppear {
                options = DisplayOption.current(presenter: model.presenterWindow?.screen)
                selection = model.audienceScreen().localizedName
            }
    }
}
