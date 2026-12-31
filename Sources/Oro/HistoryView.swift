import AppKit
import Combine
import SwiftUI

struct HistoryView: View {
    @ObservedObject var model: HistoryModel
    @ObservedObject private var history: History
    @FocusState private var listFocused: Bool
    /// The list's own selection: a List that writes `model.selection` does so while SwiftUI is drawing.
    @State private var picked: UUID?

    init(model: HistoryModel) {
        self.model = model
        history = model.history
    }

    var body: some View {
        VStack(spacing: 0) {
            if let problem = history.problem {
                HStack(alignment: .firstTextBaseline, spacing: Design.Space.s) {
                    StatusDot(status: .attention)
                    Text(problem.rawValue).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Design.HistoryList.problemSide)
                .padding(.vertical, Design.Space.s)
            }
            list
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { model.copy(model.selection) } label: {
                    Label(model.copied ? "Copied" : "Copy", systemImage: model.copied ? "checkmark" : "square.on.square")
                }
                .help(model.copied ? "Copied" : "Copy")
                .disabled(model.selected == nil)
                Button { model.delete(model.selection) } label: { Label("Delete", systemImage: "trash") }
                    .help("Delete")
                    .disabled(model.selected == nil)
                Menu {
                    Button("Paste Again") { model.pasteAgain(model.selection) }.disabled(model.selected == nil)
                    Divider()
                    Button("Clear All…") { model.confirmingClear = true }.disabled(!history.canClear)
                } label: { Label("More", systemImage: "ellipsis.circle") }
                .menuIndicator(.hidden)
                .help("More")
            }
        }
        .searchable(text: $history.search, placement: .toolbar, prompt: "Search")
        // ⌘F. A button nobody sees carries the shortcut.
        .background(Button("Find") { model.find() }.keyboardShortcut("f").hidden().accessibilityHidden(true))
        .confirmationDialog("Clear all dictation history?", isPresented: $model.confirmingClear, titleVisibility: .visible) {
            Button("Clear All", role: .destructive) { model.clearAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This cannot be undone.")
        }
        .frame(minWidth: Design.Size.historyMin.width, minHeight: Design.Size.historyMin.height)
    }

    private var list: some View {
        List(selection: $picked) {
            ForEach(model.days) { day in
                // A heading is a row with nothing to select: a List's own section header stays
                // pinned over the rows, and sections add space the design doesn't have.
                Text(day.title)
                    .font(Design.Font.panelHeading)
                    .foregroundStyle(Design.Colour.secondary)
                    .padding(.horizontal, Design.HistoryList.side)
                    .padding(.top, Design.HistoryList.headingTop)
                    .padding(.bottom, Design.HistoryList.headingBottom)
                    .accessibilityAddTraits(.isHeader)
                    .selectionDisabled()
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets())
                ForEach(day.entries) { row($0) }
            }
        }
        .onChange(of: picked) { model.selection = picked }
        .onChange(of: model.selection, initial: true) { picked = model.selection }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .focused($listFocused)
        .onAppear { listFocused = true }
        // In the search field, ⌘C and Delete stay the field's own.
        .onCommand(#selector(NSText.copy(_:))) { model.copy(model.selection) }
        .onDeleteCommand { model.delete(model.selection) }
        .onCommand(Selector(("undo:"))) { model.undo.undo() }
        .contextMenu(forSelectionType: UUID.self) { clicked in
            if let id = clicked.first {
                Button("Copy") { model.copy(id) }
                Button("Delete") { model.delete(id) }
                Button("Paste Again") { model.pasteAgain(id) }
            }
        }
        .overlay {
            if model.days.isEmpty {
                ContentUnavailableView(history.search.isEmpty ? "No dictations yet" : "No matches", systemImage: "waveform")
            }
        }
    }

    private func row(_ entry: HistoryEntry) -> some View {
        let selected = model.selection == entry.id
        return HStack(alignment: .top, spacing: Design.HistoryList.gap) {
            Text(entry.text)
                .lineSpacing(Design.HistoryList.lineSpacing)
                .foregroundStyle(selected ? Design.Colour.onAccent : Color.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(entry.date, format: .dateTime.hour().minute())
                .monospacedDigit()
                .foregroundStyle(selected ? Design.Colour.onAccent : Design.Colour.secondary)
        }
        .font(Design.Font.panel)
        .padding(.vertical, Design.HistoryList.row)
        .padding(.horizontal, Design.HistoryList.side)
        .accessibilityElement(children: .combine)
        .background(NoListHighlight())
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets())
        // Drawn here, not by the List: the fill stays readable under white for any accent.
        .listRowBackground(selected ? RoundedRectangle(cornerRadius: Design.Panel.rowRadius)
            .fill(Design.Colour.accentFill).padding(.horizontal, Design.HistoryList.inset) : nil)
    }
}

/// Turns off the highlight the List draws itself, which showed around the corners of ours.
private struct NoListHighlight: NSViewRepresentable {
    final class Finder: NSView {
        override func viewDidMoveToSuperview() { turnOff() }
        override func viewDidMoveToWindow() { turnOff() }

        func turnOff() {
            var view = superview
            while let inside = view, !(inside is NSTableView) { view = inside.superview }
            (view as? NSTableView)?.selectionHighlightStyle = .none
        }
    }

    func makeNSView(context: Context) -> Finder { Finder() }
    func updateNSView(_ view: Finder, context: Context) { view.turnOff() }
}

extension Windows {
    /// The History window, made if it isn't open. `paste` is given what Paste Again asks for,
    /// with the window already closed.
    func history(_ history: History, model made: (History) -> HistoryModel = { HistoryModel(history: $0) },
                 paste: @escaping (String, FrontApp?) -> Void) -> NSWindow {
        var model: HistoryModel?
        let window = window("History", bridging: [.toolbars], closed: { model?.close() }, dress: { window in
            window.setContentSize(Design.Size.history)
            window.toolbarStyle = .unifiedCompact
            // Rows stop under the title and toolbar, instead of showing through them. Set before
            // the window is placed, or a reopened one grows.
            window.styleMask.remove(.fullSizeContentView)
            window.backgroundColor = Design.Colour.windowFill
        }) {
            let new = made(history)
            model = new
            return HistoryView(model: new)
        }
        guard let model else { return window }  // it was open
        model.paste = { [weak window] text, app in
            window?.close()
            paste(text, app)
        }
        let search = { [weak window] in window?.toolbar?.items.lazy.compactMap { $0 as? NSSearchToolbarItem }.first }
        model.find = { search()?.beginSearchInteraction() }
        model.searchText = { search()?.searchField.stringValue }
        let workspace = NSWorkspace.shared
        // Before Oro comes forward. An app with no Dock icon leaves the menu bar with the one before it.
        model.follow([workspace.frontmostApplication, workspace.menuBarOwningApplication],
                     then: workspace.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
                        .compactMap { $0.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication }
                        .map { $0 as FrontApp }.eraseToAnyPublisher())
        return window
    }
}
