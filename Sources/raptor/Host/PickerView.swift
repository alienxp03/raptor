import SwiftUI
import AppKit
import QuartzCore

/// AppKit glyph pulse matches resh; the surrounding row keeps its stable SwiftUI identity.
private struct PinGlyph: NSViewRepresentable {
    let color: NSColor
    let revision: Int

    final class Coordinator {
        var revision = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "Pinned")?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        view.imageScaling = .scaleProportionallyUpOrDown
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: NSImageView, context: Context) {
        view.contentTintColor = color
        if revision > 0, revision != context.coordinator.revision,
           context.transaction[PinChangeTransactionKey.self],
           !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let pulse = CAKeyframeAnimation(keyPath: "transform.scale")
            pulse.values = [0.85, 1.12, 1]
            pulse.duration = PickerStyle.pinGlyphDuration
            view.layer?.add(pulse, forKey: "pin")
        }
        context.coordinator.revision = revision
    }
}

struct PickerView: View {
    @ObservedObject var model: PickerModel
    @FocusState private var field: Field?
    @State private var baseReturnFocus: Field = .base
    @State private var selectedInitialDefault = false
    @State private var errorDetailsPresented = false
    @State private var shortcutsReturnFocus: Field?
    @State private var hoveredAgentControl: String?
    private enum Field { case search, branch, base, target, agent, agentModel, agentReasoning, submit, pullRequest, shortcuts }

    /// A form scrolls only when the anchor display is too short for it, so the
    /// submit controls stay reachable; otherwise it lays out as before.
    @ViewBuilder private func fitting<Content: View>(_ form: Content) -> some View {
        if PickerStyle.isCapped(model) {
            ScrollView(.vertical) { form }
        } else {
            form
        }
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                header
                if model.page == .pr { fitting(pullRequestForm) }
                else if model.page == .create { fitting(createForm) } else { results }
                status
                footer
            }
            .opacity(model.shortcutsPresented || model.sessionDeletion != nil ? 0 : 1)
            .allowsHitTesting(!model.shortcutsPresented && model.sessionDeletion == nil)
            .disabled(model.shortcutsPresented || model.sessionDeletion != nil)
            .accessibilityHidden(model.shortcutsPresented || model.sessionDeletion != nil)
            if let deletion = model.sessionDeletion {
                DeleteSessionPage(model: model, deletion: deletion)
            } else if model.shortcutsPresented { shortcutsPage }
        }
        .font(.system(size: PickerStyle.bodyFontSize))
        .foregroundStyle(PickerStyle.foreground)
        .frame(width: PickerStyle.width, height: PickerStyle.height(for: model))
        .tint(PickerStyle.selection)
        // Color.primary and system controls follow the Rex theme, not the app's own appearance.
        .preferredColorScheme(PickerPalette.isDark ? .dark : .light)
        .id(ObjectIdentifier(model))
        .task(id: ObjectIdentifier(model)) {
            guard !Task.isCancelled else { return }
            model.onFocusSearch = { field = .search }
            model.onFocusBranch = { focusBranch() }
            model.onAdvanceFormFocus = { advanceFormFocus(backward: $0) }
        }
        .onChange(of: model.shortcutsPresented) { _, shown in
            if shown {
                shortcutsReturnFocus = field
                field = .shortcuts
            } else {
                field = shortcutsReturnFocus
            }
        }
        .onChange(of: model.sessionDeletion?.id) { _, id in
            field = id == nil ? .search : nil
        }
        .onChange(of: model.basePickerPresented) { _, shown in
            if !shown && model.page == .create { field = baseReturnFocus }
        }
        .onChange(of: model.page) { _, page in
            model.basePickerPresented = false
            selectedInitialDefault = false
            field = page == .pr ? .pullRequest : (page == .create ? .branch : .search)
            if page == .create { focusBranch() }
        }
        .onChange(of: model.renameCandidate?.id) { _, id in
            if id == nil { field = .search }
        }
        .onChange(of: model.busy) { _, busy in
            // The search field is disabled while busy, which drops its focus.
            if !busy, field == nil, !model.isForm, !model.shortcutsPresented, model.sessionDeletion == nil {
                field = .search
            }
        }
        .alert("Check out PR commit?", isPresented: $model.prCommitConfirmationPresented) {
            Button("Cancel", role: .cancel) { model.cancelPullRequestCommitCheckout() }
                .keyboardShortcut(.defaultAction)
            Button("Check out PR commit") { model.confirmPullRequestCommitCheckout() }
                .accessibilityIdentifier("confirm-pr-commit")
        } message: {
            Text(model.pullRequestCommitExplanation)
        }
    }

    private var shortcutsPage: some View {
        let shortcuts = model.shortcuts
        return VStack(spacing: 0) {
            HStack {
                Button { model.escape() } label: {
                    Label("Shortcuts", systemImage: "arrow.left")
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("shortcuts-back")
                Spacer()
            }
            .padding(.horizontal, PickerStyle.horizontalInset)
            .frame(height: PickerStyle.searchHeight)
            TextField("", text: $model.shortcutsQuery)
                .textFieldStyle(.plain)
                .pickerPlaceholder("Search shortcuts…", when: model.shortcutsQuery.isEmpty)
                .focused($field, equals: .shortcuts)
                .task { await Task.yield(); field = .shortcuts }
                .font(.system(size: PickerStyle.rowFontSize))
                .padding(.horizontal, 9)
                .frame(height: PickerStyle.searchFieldHeight)
                .background(PickerStyle.fieldBackground, in: RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, PickerStyle.listInset)
                .accessibilityLabel("Search shortcuts")
                .accessibilityIdentifier("shortcuts-search")
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(shortcuts.enumerated()), id: \.element.id) { index, shortcut in
                            if index == 0 || shortcuts[index - 1].group != shortcut.group {
                                Text(shortcut.group)
                                    .font(.system(size: PickerStyle.scaled(11), weight: .semibold))
                                    .foregroundStyle(PickerStyle.secondaryText)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, PickerStyle.rowInset)
                                    .padding(.top, 12)
                                    .padding(.bottom, 4)
                                    .accessibilityAddTraits(.isHeader)
                            }
                            shortcutRow(shortcut).id(shortcut.id)
                        }
                    }
                    .padding(.horizontal, PickerStyle.listInset)
                    .padding(.bottom, 8)
                }
                .overlay {
                    if shortcuts.isEmpty {
                        Text("No shortcuts found").foregroundStyle(PickerStyle.secondaryText)
                    }
                }
                .onChange(of: model.selectedShortcutID, initial: true) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
            Divider().overlay(PickerPalette.stroke)
            Text("↑↓ move")
                .font(.system(size: PickerStyle.scaled(11)))
                .foregroundStyle(PickerStyle.secondaryText)
                .frame(height: PickerStyle.footerHeight)
        }
        .accessibilityIdentifier("shortcuts-page")
    }

    private func shortcutRow(_ shortcut: PickerModel.Shortcut) -> some View {
        let selected = model.selectedShortcutID == shortcut.id
        return HStack(spacing: 8) {
            Text(shortcut.title)
            Spacer()
            Text(shortcut.keys).monospaced()
        }
        .font(.system(size: PickerStyle.rowFontSize, weight: selected ? .medium : .regular))
        .foregroundStyle(selected ? PickerStyle.selectionText : PickerStyle.foreground)
        .padding(.horizontal, PickerStyle.rowInset)
        .frame(height: PickerStyle.rowHeight)
        .background {
            if selected { RoundedRectangle(cornerRadius: 9).fill(PickerStyle.selectionBackground) }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.selectedShortcutID = shortcut.id }
        .accessibilityElement(children: .combine)
        .accessibilityValue(selected ? "Selected" : "")
        .accessibilityIdentifier("shortcut-row:\(shortcut.id)")
    }

    private var header: some View {
        Group {
            if model.isForm {
                HStack(spacing: 8) {
                    Image(systemName: model.page == .pr ? "arrow.down.doc" : "arrow.triangle.branch")
                        .font(.system(size: PickerStyle.scaled(11), weight: .semibold))
                        .foregroundStyle(PickerStyle.selection)
                        .frame(width: 24, height: 24)
                        .background(PickerStyle.selectionBackground, in: RoundedRectangle(cornerRadius: 7))
                        .accessibilityHidden(true)
                    Text(model.page == .pr ? "Checkout pull request" : "New worktree")
                        .font(.system(size: PickerStyle.rowFontSize, weight: .semibold))
                    if model.options.demo { demoBadge }
                    Spacer()
                }
                .padding(.horizontal, PickerStyle.horizontalInset)
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: PickerStyle.scaled(12)))
                        .foregroundStyle(PickerStyle.foreground.opacity(0.5))
                    TextField("", text: $model.query)
                        .textFieldStyle(.plain)
                        .font(.system(size: PickerStyle.rowFontSize))
                        .pickerPlaceholder(searchPrompt, when: model.query.isEmpty)
                        .focused($field, equals: .search)
                        .task { await Task.yield(); field = .search }
                        .disabled(model.busy || model.renameCandidate != nil || model.hasSessionAction)
                        .accessibilityLabel("Search \(model.heading.lowercased())")
                        .accessibilityIdentifier("picker-search")
                    if model.loading {
                        ProgressView().controlSize(.mini).accessibilityLabel("Loading results")
                    }
                    if model.options.demo { demoBadge }
                }
                .padding(.horizontal, 9)
                .frame(height: PickerStyle.searchFieldHeight)
                .background(PickerStyle.fieldBackground, in: RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, PickerStyle.listInset)
            }
        }
        .frame(height: model.isForm ? PickerStyle.createHeaderHeight : PickerStyle.searchHeight)
    }

    private var searchPrompt: String {
        if model.view == .agents { return "Search agents…" }
        if model.page == .worktrees { return "Search worktrees…" }
        return "Search sessions and directories…"
    }

    private var results: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    if model.view == .agents && model.items.first?.kind != "pr" {
                        ForEach(model.agentSections) { section in
                            Text(section.group.rawValue)
                                .font(.system(size: PickerStyle.scaled(10), weight: .semibold))
                                .foregroundStyle(PickerStyle.secondaryText)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, PickerStyle.rowInset)
                                .frame(height: PickerStyle.agentGroupHeight)
                                .padding(.top, section.id == model.agentSections.first?.id ? 0 : PickerStyle.agentGroupSpacing)
                                .accessibilityAddTraits(.isHeader)
                                .accessibilityIdentifier("agent-group:\(section.id)")
                            ForEach(section.items) { item in
                                row(item, position: model.numberedPosition(of: item)).id(item.id)
                            }
                        }
                    } else {
                        let headers = model.listHeaders
                        ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                            if let header = headers[item.id] {
                                listHeader(header, first: index == 0)
                            }
                            row(item, position: index + 1).id(item.id)
                                // Remove outgoing ink immediately; animate only the gap.
                                // A fading title overlaps the row sliding into its slot.
                                .transition(.identity)
                        }
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, PickerStyle.listInset).padding(.vertical, 4)
            }
            .scrollPosition(id: $model.scrollID)
            .overlay {
                if model.items.isEmpty {
                    Text(model.loading ? "Loading…" : (model.error == nil ? emptyMessage : "No results"))
                        .foregroundStyle(PickerStyle.secondaryText)
                }
            }
            .frame(maxHeight: .infinity)
            .accessibilityIdentifier("picker-results")
            .onChange(of: model.selectedID, initial: true) { _, id in
                // No anchor: keep visible rows still; reveal only clipped rows.
                if let id { proxy.scrollTo(id) }
            }
            .onChange(of: model.pinChangeRevision) { _, _ in
                // Pinning changes position, not identity. Reveal the moved selection.
                if let id = model.selectedID { proxy.scrollTo(id) }
            }
        }
        .id(model.listPresentation)
    }

    /// Separator naming the section that follows: recent sessions, or the
    /// machine whose folders follow.
    private func listHeader(_ header: PickerModel.ListHeader, first: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: header.symbol)
                .font(.system(size: PickerStyle.scaled(9), weight: .semibold))
            Text(header.title)
                .font(.system(size: PickerStyle.scaled(10), weight: .semibold))
                .lineLimit(1).truncationMode(.middle)
            Rectangle().fill(PickerStyle.secondaryText.opacity(0.25)).frame(height: 1)
        }
        .foregroundStyle(PickerStyle.secondaryText)
        .padding(.horizontal, PickerStyle.rowInset)
        .frame(height: PickerStyle.agentGroupHeight)
        .padding(.top, first ? 0 : PickerStyle.agentGroupSpacing)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("list-header:\(header.title)")
    }

    /// Small helpers keep each branch's type-checking surface tiny; the CI
    /// toolchain times out on the monolithic ViewBuilder.
    private func cmdBadge(_ position: Int, selected: Bool) -> some View {
        let font = Font.system(size: PickerStyle.scaled(10), weight: .medium).monospacedDigit()
        let color = selected ? PickerStyle.selectionText.opacity(0.8) : PickerStyle.foreground.opacity(0.45)
        return Text("⌘\(position)")
            .font(font)
            .foregroundStyle(color)
            .accessibilityHidden(true)
    }

    private func pinnedIcon(selected: Bool, id: String) -> some View {
        let color = selected ? PickerStyle.selectionText.opacity(0.85) : PickerStyle.selection
        return PinGlyph(color: NSColor(color), revision: model.pinAnimationID == id ? model.pinAnimationRevision : 0)
            .frame(width: 10, height: 12)
            .transition(.opacity.combined(with: .scale(scale: 0.85)))
            .transaction { transaction in
                transaction.animation = transaction[PinChangeTransactionKey.self]
                    ? .easeOut(duration: PickerStyle.pinGlyphDuration) : nil
            }
            .accessibilityLabel("Pinned")
    }

    private func agentContextLabel(_ text: String, selected: Bool) -> some View {
        let color = selected ? PickerStyle.selectionText.opacity(0.7) : PickerStyle.secondaryText
        return Text(text)
            .font(.system(size: PickerStyle.scaled(10)))
            .foregroundStyle(color)
            .lineLimit(1).truncationMode(.tail)
            .frame(maxWidth: 220, alignment: .trailing)
            .layoutPriority(2)
    }

    private func agentAgeLabel(_ age: String, updated: String?, selected: Bool) -> some View {
        let color = selected ? PickerStyle.selectionText.opacity(0.7) : PickerStyle.secondaryText
        return Text(age)
            .font(.system(size: PickerStyle.scaled(10)).monospacedDigit())
            .foregroundStyle(color)
            .fixedSize()
            .help(updated ?? "")
    }

    private func hostLabel(_ host: String, selected: Bool) -> some View {
        let color = selected ? PickerStyle.selectionText.opacity(0.7) : PickerStyle.secondaryText
        // Never truncates: the label yields its space instead.
        return Text("· " + host)
            .font(.system(size: PickerStyle.scaled(10)))
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize()
            .layoutPriority(2)
            .accessibilityLabel("On \(host)")
    }

    @ViewBuilder
    private func rowContent(_ item: PickerItem, position: Int, selected: Bool, isAgent: Bool, isSessionRow: Bool, isLauncherDir: Bool) -> some View {
            if position >= 1, position <= 9 {
                cmdBadge(position, selected: selected)
            } else if isSessionRow || isLauncherDir {
                // Keep launcher icons aligned with rows that show a shortcut.
                cmdBadge(9, selected: selected).hidden()
            }
            if item.kind == "pr" {
                Text(item.label ?? item.path).lineLimit(1).truncationMode(.middle)
            } else if isAgent {
                AgentIcon(app: item.app)
                    .frame(width: 16, height: 16)
                    .unreadCompletionBadge(item.unreadDone == true, selected: selected)
                    .accessibilityHidden(true)
                Text(item.label ?? item.agentID ?? "Agent")
                    .lineLimit(1).truncationMode(.tail).layoutPriority(1)
                ActivityIndicator(activity: item.activity,
                                  workingColor: selected ? PickerStyle.selectionText : PickerStyle.foreground,
                                  showUnread: false)
                Spacer(minLength: 8)
                if !item.agentContext.isEmpty {
                    agentContextLabel(item.agentContext, selected: selected)
                }
                if let age = item.updatedAge() {
                    agentAgeLabel(age, updated: item.updatedAt, selected: selected)
                }
            } else if isSessionRow {
                Image(systemName: "terminal.fill")
                    .font(.system(size: PickerStyle.scaled(11)))
                    .foregroundStyle(selected ? PickerStyle.selectionText.opacity(0.85) : PickerStyle.sessionText)
                    .unreadCompletionBadge(item.unreadDone == true, selected: selected)
                    .accessibilityHidden(true)
                if model.renameCandidate?.id == item.id {
                    InlineSessionNameField(text: $model.renameLabel,
                        onSubmit: { model.confirmRenameSession() },
                        onCancel: { model.cancelRenameSession() })
                        .padding(.horizontal, 7)
                        .frame(height: 24)
                        .background(PickerStyle.fieldBackground, in: RoundedRectangle(cornerRadius: 5))
                        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(PickerStyle.editingAccent, lineWidth: 1))
                        .layoutPriority(1)
                    Text("↵ Save")
                        .font(.system(size: PickerStyle.scaled(10)))
                        .foregroundStyle(PickerStyle.secondaryText)
                        .fixedSize()
                } else {
                    Text(item.label ?? item.path)
                        .foregroundStyle(selected ? PickerStyle.selectionText : PickerStyle.sessionText)
                        .lineLimit(1).truncationMode(.tail).layoutPriority(1)
                    if model.sessionCloseCandidate?.id == item.id {
                        Spacer(minLength: 8)
                        Text("Close?  ↵ Confirm")
                            .font(.system(size: PickerStyle.scaled(10)))
                            .foregroundStyle(PickerStyle.selectionText.opacity(0.8))
                            .fixedSize()
                            .help("Close all panes. Keep the worktree and branch.")
                    }
                }
            } else if let branch = item.branch {
                Text(branch + (item.isMain == true ? " · primary" : ""))
                    .lineLimit(selected ? 2 : 1).truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
            } else if isLauncherDir {
                Image(systemName: "folder")
                    .font(.system(size: PickerStyle.scaled(11)))
                    .foregroundStyle(selected ? PickerStyle.selectionText.opacity(0.85) : PickerStyle.directoryText)
                    .unreadCompletionBadge(item.unreadDone == true, selected: selected)
                    .accessibilityHidden(true)
                // Use hue, not disabled text, to distinguish folders from sessions.
                Text(displayPath(item.path))
                    .lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(selected ? PickerStyle.selectionText : PickerStyle.directoryText)
            } else {
                Text(displayPath(item.path))
                    .lineLimit(1).truncationMode(.middle)
            }
            if !isAgent && item.isPinned == true {
                pinnedIcon(selected: selected, id: item.id)
                if let shortcut = item.pinnedSessionShortcut {
                    Text(shortcut)
                        .font(.system(size: PickerStyle.scaled(10)).monospacedDigit())
                        .foregroundStyle(selected ? PickerStyle.selectionText.opacity(0.75) : PickerStyle.secondaryText)
                        .fixedSize()
                        .help("Jump to this pinned session from any Rex pane: \(shortcut)")
                        .accessibilityIdentifier("pin-shortcut:\(item.path)")
                }
            }
            if !isAgent {
                ActivityIndicator(activity: item.activity,
                                  workingColor: selected ? PickerStyle.selectionText : PickerStyle.foreground,
                                  showUnread: !isSessionRow && !(isLauncherDir && item.branch == nil), selected: selected)
            }
            if !isAgent, item.isLocal == false, let host = item.host, !host.isEmpty {
                hostLabel(host, selected: selected)
            }
        }

    private func rowHeight(_ item: PickerItem, isAgent: Bool, selected: Bool) -> CGFloat {
        if isAgent { return PickerStyle.agentRowHeight }
        if model.page == .worktrees {
            return PickerStyle.worktreeRowHeight * CGFloat(selected ? PickerStyle.branchLines(for: item) : 1)
        }
        return PickerStyle.rowHeight
    }

    private func rowHelp(_ item: PickerItem, isAgent: Bool) -> String {
        if isAgent {
            return [item.agentHelp, item.updatedAt].compactMap { $0 }.joined(separator: " · ")
        }
        return launcherRowHelp(item)
    }

    private func rowAccessibility(_ item: PickerItem, isAgent: Bool, isSessionRow: Bool) -> String {
        let primary: String
        if isAgent {
            primary = item.agentAccessibility
        } else if item.kind == "pr" || isSessionRow {
            primary = item.label ?? item.path
        } else {
            primary = displayPath(item.path) + (item.branch.map { ", branch \($0)" } ?? "")
        }
        let active = item.active == true && !isAgent ? ", Active" : ""
        let pinned = item.isPinned == true && !isAgent ? ", Pinned" : ""
        let activity = item.activityAccessibility.isEmpty ? "" : ", " + item.activityAccessibility
        let close = model.sessionCloseCandidate?.id == item.id
            ? ", Close session? Return confirms. Escape cancels. Worktree and branch kept." : ""
        let shortcut: String
        if let slot = item.pinSlot, item.pinnedSessionShortcut != nil {
            shortcut = ", Control Command \(slot) jumps to this pinned session"
        } else { shortcut = "" }
        return primary + active + pinned + shortcut + activity + close
    }

    private func row(_ item: PickerItem, position: Int = 0) -> some View {
        let selected = model.selectedID == item.id
        let isAgent = model.view == .agents && item.kind != "pr"
        let isSessionRow = model.view == .sessions && item.isSessionEntry
        let isLauncherDir = model.view == .sessions && item.kind == "dir"
        return HoverRow(selected: selected, enabled: true) {
            rowContent(item, position: position, selected: selected, isAgent: isAgent, isSessionRow: isSessionRow, isLauncherDir: isLauncherDir)
        }
        .font(.system(size: PickerStyle.rowFontSize, weight: selected ? .medium : .regular))
        .foregroundStyle(selected ? PickerStyle.selectionText : PickerStyle.foreground)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, PickerStyle.rowInset)
        .frame(height: rowHeight(item, isAgent: isAgent, selected: selected))
        .background {
            if selected && model.renameCandidate?.id != item.id {
                RoundedRectangle(cornerRadius: 9).fill(PickerStyle.selectionBackground)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            guard !model.busy, !model.loading, model.renameCandidate == nil, !model.hasSessionAction else { return }
            model.selectedID = item.id
            model.choose()
        }
        .onTapGesture {
            guard !model.busy, !model.loading, model.renameCandidate == nil, !model.hasSessionAction else { return }
            model.selectedID = item.id
        }
        .help(rowHelp(item, isAgent: isAgent))
        .accessibilityElement(children: model.renameCandidate?.id == item.id ? .contain : .ignore)
        .accessibilityLabel(rowAccessibility(item, isAgent: isAgent, isSessionRow: isSessionRow))
        .accessibilityValue(selected ? "Selected" : "")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("path-row:\(item.path)")
        .accessibilityAction {
            guard model.renameCandidate == nil, !model.hasSessionAction else { return }
            model.selectedID = item.id; model.choose()
        }
        .accessibilityActions {
            if model.canPin && selected {
                Button(item.isPinned == true ? "Unpin row" : "Pin row") { model.togglePin() }
            }
            if model.sessionCloseCandidate?.id == item.id {
                Button("Confirm close session") { model.confirmCloseSession(item) }
                Button("Cancel close session") { model.escape() }
            }
        }
    }

    private var selectedWorktreePath: some View {
        Group {
            if let selected = model.selected {
                Text(displayPath(selected.path))
                    .font(.system(size: PickerStyle.scaled(12))).foregroundStyle(PickerStyle.secondaryText)
                    .textSelection(.enabled)
                    .lineLimit(2).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(selected.path)
            }
        }
        .padding(.horizontal, PickerStyle.listInset + PickerStyle.rowInset)
        .frame(height: PickerStyle.selectedPathHeight, alignment: .leading)
        .accessibilityIdentifier("selected-worktree-path")
    }

    private var pullRequestForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                formLabel("Pull request")
                TextField("GitHub pull request URL", text: $model.prInput,
                          prompt: Text(verbatim: "https://github.com/owner/repo/pull/123")
                            .foregroundColor(PickerStyle.foreground.opacity(0.45)))
                    .textFieldStyle(.plain).disableAutocorrection(true)
                    .foregroundStyle(PickerStyle.foreground)
                    .padding(.horizontal, 9).frame(height: PickerStyle.controlHeight)
                    .modifier(PickerFormField(focused: field == .pullRequest))
                    .focused($field, equals: .pullRequest)
                    .task { await Task.yield(); field = .pullRequest }
                    .onSubmit { model.openPullRequest() }
                    .disabled(model.busy || model.createdPath != nil)
                    .accessibilityLabel("GitHub pull request URL")
                    .accessibilityIdentifier("pr-input")
            }
            pathRow("Title", value: model.pullRequest?.title ?? "—", path: nil, identifier: "pr-title")
            if let state = model.pullRequest?.state, !state.isEmpty {
                pathRow("Status", value: state.capitalized + (model.pullRequest?.headDeleted == true ? " · branch deleted" : ""),
                        path: nil, identifier: "pr-state")
            }
            pathRow("Repo", value: pullRequestRepoLabel, path: model.pullRequest?.repo)
            pathRow("Branch", value: model.pullRequest?.branch ?? "—", path: nil, identifier: "pr-branch")
            pathRow("Destination", value: (model.createdPath ?? model.pullRequest?.path).map(displayPath) ?? "Resolved by Worktrunk", path: model.createdPath ?? model.pullRequest?.path)
            openTargetControl
            if let stage = model.prStage {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    Text(stage).font(.system(size: PickerStyle.scaled(12)))
                }
                .accessibilityIdentifier("pr-progress")
            }
        }
        .padding(.horizontal, PickerStyle.horizontalInset).padding(.vertical, 8)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var pullRequestRepoLabel: String {
        let path = model.pullRequest?.repo.map(displayPath) ?? "From PR URL"
        return model.pullRequest?.cloneRequired == true ? "Will clone to \(path)" : path
    }

    private var pullRequestActionLabel: String {
        if model.busy { return model.prStage ?? "Opening session" }
        if model.createdPath != nil { return "Retry opening" }
        if model.requiresPullRequestCommitChoice { return "Check out PR commit…" }
        return model.pullRequest?.existing == true ? "Open existing" : "Open PR"
    }

    private var pullRequestSubmitButton: some View {
        Button { model.openPullRequest() } label: {
            formActionLabel(model.busy ? "Opening…" : pullRequestActionLabel, enabled: model.canOpenPullRequest)
        }
        .buttonStyle(.plain).focusable().focused($field, equals: .submit)
        .keyboardShortcut(.return, modifiers: .command)
        .onKeyPress(.return) { model.openPullRequest(); return .handled }
        .disabled(!model.canOpenPullRequest)
        .accessibilityIdentifier("pr-submit")
    }

    private var createForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            pathRow("Repo", value: model.repo.map(displayPath) ?? "Loading…", path: model.repo)
            HStack(spacing: 10) {
                formLabel("Branch")
                TextField("", text: Binding(get: { model.branch }, set: { model.editBranch($0) }))
                    .disableAutocorrection(true)
                    .textFieldStyle(.plain)
                    .pickerPlaceholder("feat/my-change", when: model.branch.isEmpty)
                    .padding(.horizontal, 9)
                    .frame(height: PickerStyle.controlHeight)
                    .modifier(PickerFormField(focused: field == .branch))
                    .focused($field, equals: .branch)
                    .task { await Task.yield(); field = .branch; selectInitialBranchDefault() }
                    .onChange(of: model.branch) { _, _ in selectInitialBranchDefault() }
                    .onSubmit { model.submitBranch() }
                    .disabled(model.createdPath != nil)
                    .accessibilityLabel("New branch name").accessibilityIdentifier("create-branch")
            }
            HStack(spacing: 10) {
                formLabel("Base")
                optionButton(model.base.isEmpty ? "Choose a local branch…" : model.base,
                             presented: model.basePickerPresented, focused: field == .base,
                             identifier: "create-base", placeholder: model.base.isEmpty, fill: true,
                             help: "Open with Up, Down, Return, or Space. Search local branches; Return selects.") {
                    presentBasePicker()
                }
                .focused($field, equals: .base)
                .disabled(model.createdPath != nil || model.loading)
                .accessibilityLabel("Base branch: \(model.base)")
                .popover(isPresented: $model.basePickerPresented, arrowEdge: .bottom) {
                    BranchPickerPopover(current: model.base, initialBranches: model.branches,
                        search: { try await model.searchBaseBranches($0) },
                        choose: { value in
                            model.base = value
                            baseReturnFocus = .target
                            model.basePickerPresented = false
                        })
                }
            }
            openTargetControl
            pathRow("Destination", value: destinationLabel, path: model.createdPath ?? model.destination ?? model.destinationRoot)
            if !model.branch.isEmpty, model.previewReady, let validation = model.validationError {
                Text(validation).font(.system(size: PickerStyle.scaled(12))).foregroundStyle(.orange).lineLimit(2)
                    .accessibilityIdentifier("create-validation")
            }
            if model.createdPath == nil { agentControls }
        }
        .padding(.horizontal, PickerStyle.horizontalInset).padding(.vertical, 8)
        .disabled(model.busy).frame(maxHeight: .infinity, alignment: .top)
    }

    private func formLabel(_ title: String) -> some View {
        Text(title).font(.system(size: PickerStyle.scaled(12))).foregroundStyle(PickerStyle.secondaryText)
            .frame(width: 90, alignment: .leading)
    }

    // MARK: Agent launch section (⌃⌥O cycles agents)

    private var agentControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider().overlay(PickerPalette.stroke).padding(.vertical, 3)
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: PickerStyle.scaled(10), weight: .semibold))
                    .foregroundStyle(PickerStyle.selection)
                Text("Agent launch").font(.system(size: PickerStyle.scaled(11), weight: .semibold))
                    .foregroundStyle(PickerStyle.secondaryText)
                Spacer()
                Button("Save as default") { model.saveAgentDefaults() }
                    .buttonStyle(.plain)
                    .font(.system(size: PickerStyle.scaled(10)))
                    .foregroundStyle(PickerStyle.selection)
                    .disabled(model.busy || model.agentCatalogLoading)
                    .help("Save these agent, model, and reasoning values for new worktrees.")
                    .accessibilityIdentifier("save-agent-defaults")
            }
            agentPickerRow
            agentModelRow
            agentReasoningRow
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agent launch")
        .accessibilityIdentifier("create-agent-section")
    }

    private var agentPickerRow: some View {
        HStack(spacing: 10) {
            formLabel("Agent")
            optionButton(model.agentDisplayLabel, presented: model.agentPickerPresented,
                         focused: field == .agent, identifier: "create-agent") {
                model.agentPickerPresented = true
            }
            .focused($field, equals: .agent)
            .popover(isPresented: $model.agentPickerPresented, arrowEdge: .bottom) {
                DropdownPopover(
                    options: [DropdownPopover.Option(id: "none", label: "No agent")]
                        + model.agentChoices.map { DropdownPopover.Option(id: $0, label: model.agentDisplayName($0)) },
                    current: model.agent, identifier: "agent-option-picker", optionIdentifier: "agent-option") { value in
                        model.selectAgent(value)
                    }
            }
            Spacer(minLength: 0)
        }
    }

    private var agentModelRow: some View {
        HStack(spacing: 10) {
            formLabel("Model")
            optionButton(model.selectedModelLabel, presented: model.agentModelPickerPresented,
                         focused: field == .agentModel, identifier: "create-agent-model", monospaced: true) {
                model.agentModelPickerPresented = true
            }
            .focused($field, equals: .agentModel)
            .disabled(model.agent == "none" || model.agentCatalogModels.isEmpty)
            .help(model.selectedModelLabel)
            .popover(isPresented: $model.agentModelPickerPresented, arrowEdge: .bottom) {
                DropdownPopover(
                    options: model.agentCatalogModels.map { row in
                        DropdownPopover.Option(
                            id: row.selectionID, label: row.selectionID,
                            detail: agentModelDetail(row))
                    },
                    current: model.selectedModelOptionID,
                    emptyMessage: model.agentCatalogLoading ? "Discovering models…" : (model.agentCatalogWarning ?? "No models found"),
                    monospaced: true, identifier: "agent-option-picker", optionIdentifier: "agent-model-option") { value in
                        if let row = model.agentCatalogModels.first(where: { $0.selectionID == value }) {
                            model.selectAgentModel(row)
                        }
                    }
            }
            if model.agentCatalogLoading, model.agentCatalogModels.isEmpty {
                ProgressView().controlSize(.mini)
            }
            if let warning = model.agentCatalogWarning, !warning.isEmpty {
                Text(warning).font(.system(size: PickerStyle.scaled(10))).foregroundStyle(.orange).lineLimit(1)
                    .help(warning).accessibilityIdentifier("agent-catalog-warning")
            }
            Spacer(minLength: 0)
        }
    }

    private var agentReasoningRow: some View {
        HStack(spacing: 10) {
            formLabel("Reasoning")
            optionButton(model.selectedReasoningLabel,
                presented: model.agentReasoningPickerPresented,
                focused: field == .agentReasoning, identifier: "create-agent-reasoning") {
                model.agentReasoningPickerPresented = true
            }
            .focused($field, equals: .agentReasoning)
            .disabled(model.agent == "none" || model.agentReasoningChoices.isEmpty)
            .popover(isPresented: $model.agentReasoningPickerPresented, arrowEdge: .bottom) {
                DropdownPopover(
                    options: model.agentReasoningChoices.map { level in
                        DropdownPopover.Option(id: level)
                    },
                    current: model.selectedReasoningLabel,
                    identifier: "agent-option-picker", optionIdentifier: "agent-reasoning-option") { value in
                        model.selectAgentReasoning(value)
                    }
            }
            Spacer(minLength: 0)
        }
    }

    private func agentModelDetail(_ row: AgentModelPayload) -> String {
        var parts: [String] = []
        if row.displayLabel != row.id { parts.append(row.displayLabel) }
        if let reasoning = row.defaultReasoning, !reasoning.isEmpty { parts.append("default " + reasoning) }
        return parts.joined(separator: " · ")
    }

    private func dropdownChevron(highlighted: Bool) -> some View {
        Image(systemName: "chevron.down")
            .font(.system(size: PickerStyle.scaled(10), weight: .semibold))
            .foregroundStyle(highlighted ? PickerStyle.selection : PickerStyle.secondaryText)
    }

    /// The one trigger for every dropdown: same surface, chevron, hover, focus, and open keys.
    private func optionButton(_ title: String, presented: Bool, focused: Bool, identifier: String,
                              monospaced: Bool = false, placeholder: Bool = false, fill: Bool = false,
                              fontSize: CGFloat = 12, help: String? = nil,
                              action: @escaping () -> Void) -> some View {
        let highlighted = focused || presented
        let hovered = hoveredAgentControl == identifier
        return Button {
            guard !presented else { return }
            action()
        } label: {
            HStack(spacing: 9) {
                Text(title)
                    .font(.system(size: PickerStyle.scaled(fontSize), weight: .regular, design: monospaced ? .monospaced : .default))
                    .lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(placeholder ? PickerStyle.foreground.opacity(0.45) : PickerStyle.foreground.opacity(0.9))
                if fill { Spacer(minLength: 0) }
                dropdownChevron(highlighted: highlighted || hovered)
            }
            .modifier(PickerDropdownControl(highlighted: highlighted, hovered: hovered))
        }
        .buttonStyle(.plain)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(keys: PickerDropdownControl.openKeys, phases: [.down, .repeat]) { _ in
            guard !presented else { return .handled }
            action()
            return .handled
        }
        .onHover { hovering in
            if hovering { hoveredAgentControl = identifier }
            else if hoveredAgentControl == identifier { hoveredAgentControl = nil }
        }
        .help(help ?? title)
        .accessibilityIdentifier(identifier)
    }

    private func pathRow(_ title: String, value: String, path: String?, identifier: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            formLabel(title)
            Text(value).font(.system(size: PickerStyle.scaled(12)))
                .foregroundStyle(path == nil ? PickerStyle.secondaryText : PickerStyle.foreground.opacity(0.85))
                .textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(path ?? value)
                .accessibilityIdentifier(identifier ?? (title == "Repo" ? "create-repo" : "create-destination"))
        }
    }

    private var destinationLabel: String {
        if let path = model.createdPath ?? model.destination { return displayPath(path) }
        if model.loading { return "Loading…" }
        if model.branch.isEmpty, let root = model.destinationRoot { return displayPath(root) }
        return model.branch.isEmpty ? "Loading destination…" : "Checking destination…"
    }

    private var createActionLabel: String {
        if model.busy { return model.createdPath == nil ? "Creating…" : "Opening…" }
        if model.createdPath != nil { return model.error == nil ? "Open worktree" : "Retry opening" }
        return "Create"
    }

    private var createSubmitButton: some View {
        Button { model.create() } label: {
            formActionLabel(createActionLabel, enabled: model.canSubmitForm)
        }
        .buttonStyle(.plain)
        .focusable().focused($field, equals: .submit)
        .keyboardShortcut(.return, modifiers: .command)
        .onKeyPress(.return) {
            if model.canSubmitForm { model.create() }
            return .handled
        }
        .disabled(!model.canSubmitForm)
        .accessibilityLabel(createActionLabel)
        .accessibilityIdentifier(model.createdPath == nil ? "create-submit" : "open-created")
    }

    private func formActionLabel(_ title: String, enabled: Bool) -> some View {
        HStack(spacing: 8) {
            Text(title).fontWeight(.medium)
            Text("⌘↵").opacity(0.65)
        }
        .foregroundStyle(enabled ? PickerStyle.selectionText : PickerStyle.secondaryText)
        .padding(.horizontal, 10)
        .frame(height: 22)
        .background(enabled ? PickerStyle.selectionBackground : PickerStyle.foreground.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8)
            .strokeBorder(field == .submit ? PickerStyle.selection : Color.clear))
    }

    private func selectInitialBranchDefault() {
        // macOS 14 has no TextField selection binding. Use only its active editor;
        // never move focus or select after the user has changed the value.
        let value = model.branch
        guard !selectedInitialDefault, !model.branchWasEdited, !value.isEmpty, field == .branch else { return }
        DispatchQueue.main.async {
            guard !selectedInitialDefault, field == .branch, !model.branchWasEdited,
                  model.branch == value, let editor = NSApp.keyWindow?.firstResponder as? NSTextView,
                  editor.isFieldEditor, editor.string == value else { return }
            editor.selectAll(nil)
            selectedInitialDefault = true
        }
    }

    /// The Branch field may mount after the page switch; retry on the next turn.
    private func focusBranch() {
        guard model.page == .create, model.createdPath == nil else { return }
        baseReturnFocus = .base
        field = .branch
        DispatchQueue.main.async {
            guard model.page == .create, model.createdPath == nil, !model.hasPopover,
                  !model.basePickerPresented, !model.targetPickerPresented else { return }
            field = .branch
        }
    }

    private func presentBasePicker() {
        guard !model.loading, !model.busy, model.createdPath == nil else { return }
        baseReturnFocus = .base
        field = .base
        model.basePickerPresented = true
    }

    private func advanceFormFocus(backward: Bool) {
        guard model.isForm, !model.busy, !model.basePickerPresented else { return }
        if model.page == .pr {
            var fields: [Field] = model.createdPath == nil ? [.pullRequest, .target] : [.target]
            if model.canOpenPullRequest { fields.append(.submit) }
            let current = fields.firstIndex(of: field ?? .pullRequest) ?? (backward ? 0 : -1)
            field = fields[(current + (backward ? fields.count - 1 : 1)) % fields.count]
            return
        }
        var fields: [Field] = model.createdPath == nil ? (model.loading ? [.branch] : [.branch, .base]) : []
        if !model.targets.isEmpty { fields.append(.target) }
        if model.createdPath == nil {
            fields.append(.agent)
            if model.agent != "none" {
                if !model.agentCatalogModels.isEmpty { fields.append(.agentModel) }
                if !model.agentReasoningChoices.isEmpty { fields.append(.agentReasoning) }
            }
        }
        if model.canSubmitForm { fields.append(.submit) }
        let current = fields.firstIndex(of: field ?? .branch) ?? (backward ? 0 : -1)
        field = fields[(current + (backward ? fields.count - 1 : 1)) % fields.count]
    }

    @ViewBuilder private var status: some View {
        if let error = model.error {
            HStack(alignment: .top, spacing: 8) {
                Text(verbatim: PickerStyle.errorSummary(error))
                    .foregroundStyle(.red).accessibilityIdentifier("picker-error")
                    .lineLimit(2).textSelection(.enabled).help(error)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Details…") { errorDetailsPresented = true }
                    .buttonStyle(.plain)
                    .foregroundStyle(PickerStyle.foreground)
                    .accessibilityIdentifier("picker-error-details")
                    .popover(isPresented: $errorDetailsPresented, arrowEdge: .top) {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("Operation failed").fontWeight(.semibold)
                                Spacer()
                                Button("Copy error") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(error, forType: .string)
                                }
                            }
                            ScrollView {
                                Text(verbatim: error)
                                    .font(.system(size: PickerStyle.scaled(12), design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .font(.system(size: PickerStyle.scaled(12)))
                        .foregroundStyle(PickerStyle.foreground)
                        .padding(16).frame(width: 560, height: 280)
                        .pickerGlass()
                    }
            }
            .font(.system(size: PickerStyle.scaled(11)))
            .padding(.horizontal, 10).padding(.vertical, 4)
        } else if let notice = model.notice {
            Text(notice).foregroundStyle(PickerStyle.secondaryText).accessibilityIdentifier("picker-notice")
                .font(.system(size: PickerStyle.scaled(11))).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).padding(.vertical, 4)
        }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                if model.splitMode {
                    Text("Split ⌃P   j↓  l→").accessibilityIdentifier("keyboard-hint")
                } else if model.view == .agents {
                    EmptyView()
                } else if model.isForm {
                    if model.createdPath != nil {
                        Button("Discard recovery") { model.discardCreatedRecovery() }
                            .disabled(model.busy)
                            .help("Keep the worktree, but forget Retry opening and dismiss the picker.")
                            .accessibilityIdentifier("discard-created-recovery")
                    } else {
                        Text("⌃O target · ⌃⌥O agent · ⌃⌥M model · ⌃⌥R reasoning").accessibilityIdentifier("keyboard-hint")
                    }
                } else {
                    openTargetControl
                    if model.showsHostFilter { hostFilterControl }
                }
                Spacer(minLength: 0)
                if model.page != .create {
                    Button("Shortcuts ⌘/") { model.toggleShortcuts() }
                        .disabled(model.busy)
                        .help("Search keyboard shortcuts (⌘/)")
                        .accessibilityIdentifier("show-shortcuts")
                }
                if !model.isForm && !model.splitMode {
                    if model.view == .sessions && model.page == .directories {
                        Button(model.selected?.isPinned == true ? "⇧⌘P Unpin" : "⇧⌘P Pin") { model.togglePin() }
                            .font(.system(size: PickerStyle.scaled(10)))
                            .disabled(!model.canPin)
                            .help("Pin or unpin selected row (⇧⌘P)")
                            .accessibilityIdentifier("toggle-pin")
                    }
                    Button("⇧⌘C PR") { model.beginPullRequest() }
                        .font(.system(size: PickerStyle.scaled(10)))
                        .disabled(model.busy || !model.contextReady || model.createdPath != nil)
                        .help("Checkout pull request (⇧⌘C)")
                        .accessibilityLabel("Checkout pull request")
                        .accessibilityIdentifier("open-pull-request")
                }
                if model.view == .agents {
                    Button("↵") { model.choose() }.disabled(!model.canOpen)
                        .help("Open selected result (Return)")
                        .accessibilityLabel("Open selected result")
                        .accessibilityIdentifier("open-selected")
                } else if model.page == .directories && !model.splitMode {
                    sessionActions
                }
                if model.page == .create { createSubmitButton }
                if model.page == .pr { pullRequestSubmitButton }
            }
            .frame(height: PickerStyle.footerHeight)
        }
        .disabled(model.renameCandidate != nil || model.hasSessionAction)
        .font(.system(size: PickerStyle.scaled(11))).foregroundStyle(PickerStyle.foreground.opacity(0.65))
        .lineLimit(1)
        .buttonStyle(.plain)
        .padding(.horizontal, PickerStyle.horizontalInset)
        .frame(height: PickerStyle.footerHeight)
        .overlay(alignment: .top) {
            Divider().overlay(PickerPalette.stroke)
        }
    }

    private var sessionActions: some View {
        HStack(spacing: 12) {
            Button("↵") { model.choose() }.disabled(!model.canOpen)
                .help("Open selected result (Return)")
                .accessibilityLabel("Open selected result")
                .accessibilityIdentifier("open-selected")
            if model.selected?.kind == "session" {
                Button("⌃R Rename") { model.beginRenameSession() }
                    .disabled(!model.canOpen)
                    .accessibilityIdentifier("rename-session")
                Button("⌃X Close") { model.askCloseSession() }
                    .disabled(!model.canOpen)
                    .accessibilityIdentifier("remove-session")
                Button("⇧⌘X Delete") { model.beginDeleteSession() }
                    .disabled(!model.canOpen)
                    .accessibilityIdentifier("delete-session")
            }
        }
        .font(.system(size: PickerStyle.scaled(10)))
        .fixedSize()
        .accessibilityIdentifier("session-actions")
    }

    private var openTargetControl: some View {
        HStack(spacing: model.isForm ? 10 : 6) {
            if model.isForm { formLabel("Open in") }
            else { Text("Open in:").font(.system(size: PickerStyle.scaled(11))).foregroundStyle(PickerStyle.foreground.opacity(0.75)) }
            optionButton(PickerModel.targetLabel(model.target), presented: model.targetPickerPresented,
                         focused: field == .target, identifier: "open-target", fontSize: model.isForm ? 12 : 11,
                         help: "Choose where to open. Press Ctrl+O or Ctrl+Shift+O to change.") {
                model.targetPickerPresented = true
            }
            .focused($field, equals: .target)
            .fixedSize().disabled(model.busy || model.targets.isEmpty)
            .accessibilityLabel("Open in: \(PickerModel.targetLabel(model.target))")
            .popover(isPresented: $model.targetPickerPresented, arrowEdge: .bottom) {
                DropdownPopover(
                    options: model.targets.map { DropdownPopover.Option(id: $0, label: PickerModel.targetLabel($0)) },
                    current: model.target, identifier: "target-picker", optionIdentifier: "target-option") { value in
                        model.target = value
                        model.targetPickerPresented = false
                    }
            }
            if !model.isForm {
                Text("⌃O").font(.system(size: PickerStyle.scaled(10))).foregroundStyle(PickerStyle.foreground.opacity(0.65))
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    /// Cycles the machine filter; ⌃S / ⌃⇧S do the same from the keyboard.
    private var hostFilterControl: some View {
        Button { model.cycleHostFilter(backward: false) } label: {
            HStack(spacing: 4) {
                Text(model.hostFilterLabel(model.hostFilter))
                    .font(.system(size: PickerStyle.scaled(11), weight: model.hostFilter.isEmpty ? .regular : .medium))
                    .foregroundStyle(PickerStyle.foreground.opacity(model.hostFilter.isEmpty ? 0.75 : 0.9))
                Text("⌃S").font(.system(size: PickerStyle.scaled(10))).foregroundStyle(PickerStyle.foreground.opacity(0.65))
            }
        }
        .buttonStyle(.plain)
        .focusable(false)
        .fixedSize()
        .disabled(model.busy || !model.contextReady)
        .help("Show one machine's sessions and directories. Press Ctrl+S or Ctrl+Shift+S to change.")
        .accessibilityLabel("Machine filter: \(model.hostFilterLabel(model.hostFilter))")
        .accessibilityIdentifier("host-filter")
    }

    private var demoBadge: some View {
        Text("Demo").font(.system(size: PickerStyle.scaled(10))).foregroundStyle(.tertiary)
            .accessibilityIdentifier("demo-indicator")
    }

    private func displayPath(_ path: String) -> String {
        PathDisplay.abbreviate(path, home: model.options.demo ? "/Users/demo" : NSHomeDirectory())
    }

    /// Row tooltip: host and open context — never the raw session id.
    private func launcherRowHelp(_ item: PickerItem) -> String {
        if model.view != .sessions {
            return item.path
        }
        var parts: [String] = []
        if let shortcut = item.pinnedSessionShortcut { parts.append("\(shortcut) jumps here from Rex") }
        if item.kind == "session" {
            parts.append("Session")
            if item.active == true { parts.append("Current session") }
        } else {
            parts.append("Directory")
            if let host = item.host, host != "This Mac" { parts.append("on \(host)") }
        }
        if let host = item.host, host != "This Mac" { parts.append("via \(host)") }
        return parts.joined(separator: " · ")
    }

    private var emptyMessage: String {
        if model.view == .agents { return "No matching agents" }
        if model.page == .worktrees { return "No matching worktrees" }
        return "No matching sessions or directories"
    }
}

// All selector triggers share one themed surface, radius, outline and focus state.
private struct PickerDropdownControl: ViewModifier {
    /// Keys that open a focused dropdown: arrows, Return, keypad Enter, and Space.
    static let openKeys: Set<KeyEquivalent> = DropdownKeys.choose.union([.upArrow, .downArrow])

    let highlighted: Bool
    var hovered = false

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 9)
            .frame(height: PickerStyle.controlHeight)
            .background(PickerStyle.fieldBackground, in: RoundedRectangle(cornerRadius: PickerStyle.formControlRadius))
            .overlay(RoundedRectangle(cornerRadius: PickerStyle.formControlRadius).strokeBorder(
                highlighted ? PickerStyle.selection.opacity(0.85) : (hovered ? PickerStyle.foreground.opacity(0.25) : PickerPalette.stroke),
                lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: PickerStyle.formControlRadius))
    }
}

// Use the same search surface for editable form fields; the accent marks focus.
private struct PickerFormField: ViewModifier {
    let focused: Bool

    func body(content: Content) -> some View {
        content
            .background(PickerStyle.fieldBackground, in: RoundedRectangle(cornerRadius: PickerStyle.formControlRadius))
            .overlay(RoundedRectangle(cornerRadius: PickerStyle.formControlRadius)
                .strokeBorder(focused ? PickerStyle.selection.opacity(0.85) : PickerPalette.stroke, lineWidth: 1))
    }
}

// Rows brighten under the cursor without stealing the selection.
private struct HoverRow<Content: View>: View {
    let selected: Bool
    let enabled: Bool
    @ViewBuilder let content: () -> Content
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) { content() }
            .background {
                if hovering, !selected, enabled {
                    RoundedRectangle(cornerRadius: 9).fill(PickerStyle.foreground.opacity(0.05))
                }
            }
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.1), value: hovering)
    }
}
