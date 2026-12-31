import OroSpeech
import SwiftUI

private protocol Sizable: NSViewController {
    var sizingOptions: NSHostingSizingOptions { get set }
}

extension NSHostingController: Sizable {}

/// What Settings asks the app to do.
struct SettingsActions {
    var changeHotkey: () -> Void = {}
    var download: (SpeechModel) -> Void = { _ in }
    var installUpdate: () -> Void = {}
    var editWords: () -> Void = {}
    var whatsNew: () -> Void = {}
}

struct SettingsView: View {
    @ObservedObject var settings: Settings
    @ObservedObject var updater: Updater
    @ObservedObject var permissions: Permissions
    let session: SettingsSession  // only the audio page watches it, so a level redraws no more
    var actions = SettingsActions()
    /// What to say of the permissions, in place of what macOS says: for pictures and tests.
    var pretend: PermissionFacts?
    var downloaded: (SpeechModel) -> Bool = { $0.isDownloaded }
    @FocusState private var sidebarFocused: Bool
    /// The sidebar's own selection: a List that writes `settings.page` does so while SwiftUI is drawing.
    @State private var picked: SettingsPage?
    private typealias Size = Design.Prefs

    init(updater: Updater, permissions: Permissions, session: SettingsSession, actions: SettingsActions = .init()) {
        settings = session.settings
        self.updater = updater
        self.permissions = permissions
        self.session = session
        self.actions = actions
    }

    private var facts: PermissionFacts { pretend ?? permissions.facts }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            VStack(alignment: .leading, spacing: 0) {
                Text(settings.page.title).font(Design.Font.pageTitle)
                    .padding(.horizontal, Size.padding)
                    .frame(height: Size.titleStrip)
                    .accessibilityAddTraits(.isHeader)
                ScrollView {
                    page.buttonStyle(CapsuleButtonStyle())
                        .padding(.horizontal, Size.padding).padding(.top, Design.Space.xxs).padding(.bottom, Size.padding)
                }
                .clipped()  // left alone, it runs up under the clear title bar and its rows over the title
            }
        }
        .font(Design.Font.panel)
        .frame(width: Size.window.width, height: Size.window.height)
        .background(Design.Colour.window)
        .ignoresSafeArea()
    }

    /// A title bar with no words, tall enough to sit its buttons over the sidebar.
    static func dress(_ window: NSWindow) {
        window.titleVisibility = .hidden  // the title itself stays: `Windows` finds it by that
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unified
        window.styleMask.remove([.miniaturizable, .resizable])
        // Sized here: left to itself the view adds the title bar's height to its own.
        (window.contentViewController as? Sizable)?.sizingOptions = []
        window.setContentSize(Design.Prefs.window)
    }

    private var sidebar: some View {
        List(SettingsPage.allCases, id: \.self, selection: $picked) { page in
            SidebarRow(page: page, selected: page == settings.page, badge: page == .permissions ? facts.missing : 0)
                .listRowInsets(EdgeInsets())  // or the list adds its own room above and below
        }
        // A command-click takes the highlight off the page that stays open, so it goes back.
        .onChange(of: picked) { if let picked { settings.page = picked } else { picked = settings.page } }
        .onChange(of: settings.page, initial: true) { picked = settings.page }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .environment(\.sidebarRowSize, .small)  // so the row is as high as `SidebarRow` makes it
        .focused($sidebarFocused)
        .onAppear { sidebarFocused = true }  // so the arrows work at once
        .padding(.top, Size.sidebarTop)
        .frame(width: Size.sidebar)
        .background(RoundedRectangle(cornerRadius: Size.sidebarRadius).fill(Design.Colour.sidebar))
        .padding(Size.sidebarInset)
        .padding(.trailing, -Size.sidebarInset)
        .accessibilityLabel("Pages")
    }

    @ViewBuilder private var page: some View {
        VStack(spacing: Size.groupGap) {
            switch settings.page {
            case .general: GeneralPage(settings: settings, facts: facts, actions: actions)
            case .audio: AudioPage(settings: settings, session: session, test: session.test, facts: facts)
            case .model: ModelPage(settings: settings, actions: actions, downloaded: downloaded)
            case .permissions: PermissionsPage(facts: facts, permissions: permissions)
            case .about: AboutPage(updater: updater, actions: actions)
            }
        }
    }
}

private struct SidebarRow: View {
    let page: SettingsPage
    let selected: Bool
    let badge: Int

    var body: some View {
        HStack(spacing: Design.Prefs.sidebarGap) {
            // `.primary` follows the row: white on the accent, ink while another view has the keys.
            Image(systemName: page.symbol)
                .font(Design.Font.sidebarIcon)
                .foregroundStyle(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(Design.Colour.settingsAccent))
                .frame(width: Design.Prefs.sidebarIcon)
                .accessibilityHidden(true)
            Text(page.title).font(Design.Font.panel).lineLimit(1)
            Spacer(minLength: 0)
            if badge > 0 {
                Text("\(badge)").font(Design.Font.badge).foregroundStyle(Design.Colour.onAccent)
                    .frame(width: Design.Prefs.badge, height: Design.Prefs.badge)
                    .background(Circle().fill(Design.Colour.badge))
                    .accessibilityLabel("\(badge) needed")
            }
        }
        .fontWeight(.regular)  // the selected page too
        .frame(height: Design.Prefs.sidebarRow)
        .accessibilityElement(children: .combine)
    }
}
