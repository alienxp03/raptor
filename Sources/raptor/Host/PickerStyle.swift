import AppKit
import SwiftUI

struct PinChangeTransactionKey: TransactionKey {
    static let defaultValue = false
}

// Rex-native metrics and palette. Sampled from the Rex Beta picker window
// (2x capture): compact 28pt rows, warm dark surface, amber selection.
@MainActor
enum PickerStyle {
    /// Follows Rex's interface text size; see PickerPalette.scale.
    static var scale: CGFloat { PickerPalette.scale }
    static func scaled(_ size: CGFloat) -> CGFloat { size * scale }
    static var width: CGFloat { 640 * scale }
    static let topInset: CGFloat = 72
    static var radius: CGFloat { 16 * scale }
    static var bodyFontSize: CGFloat { 13 * scale }
    static var rowFontSize: CGFloat { 13 * scale }
    static var titleFontSize: CGFloat { 14 * scale }
    static var controlHeight: CGFloat { 26 * scale }
    static var formControlRadius: CGFloat { 10 * scale }
    static var horizontalInset: CGFloat { 10 * scale }
    static var listInset: CGFloat { 6 * scale }
    /// Every dropdown list popover shares one width.
    static var dropdownWidth: CGFloat { 360 * scale }
    static var rowInset: CGFloat { 12 * scale }
    static var createHeight: CGFloat { 240 * scale }
    static var searchHeight: CGFloat { 40 * scale }
    static var searchFieldHeight: CGFloat { 30 * scale }
    static var createHeaderHeight: CGFloat { searchHeight }
    static var footerHeight: CGFloat { 34 * scale }
    static let maxVisibleRows = 16
    static var rowHeight: CGFloat { 32 * scale }
    static var unreadIndicatorSize: CGFloat { 5 * scale }
    static let pinReorderDuration = 0.24
    static let pinGlyphDuration = 0.16
    static let sessionRemovalDuration = pinReorderDuration

    static func animatesSessionRemoval(reduceMotion: Bool, visible: Bool, candidate: PickerItem,
                                       previous: [PickerItem], updated: [PickerItem]) -> Bool {
        guard !reduceMotion, visible, candidate.kind == "session", previous.count == updated.count + 1 else { return false }
        return previous.filter { $0.id != candidate.id || $0.host != candidate.host } == updated
    }

    static func animatesPinChanges(reduceMotion: Bool, previous: [PickerItem], updated: [PickerItem]) -> Bool {
        !reduceMotion && !previous.isEmpty && previous.count == updated.count
            && Set(previous.map(\.id)) == Set(updated.map(\.id))
    }
    static var agentRowHeight: CGFloat { 32 * scale }
    static var agentGroupHeight: CGFloat { 22 * scale }
    static var agentGroupSpacing: CGFloat { 8 * scale }
    static var worktreeRowHeight: CGFloat { 28 * scale }
    static var selectedPathHeight: CGFloat { 32 * scale }

    // Colors forward to PickerPalette, which the Go backend refreshes with
    // the active Rex theme while the panel is visible.
    static var selection: Color { PickerPalette.selection }
    // Composite explicitly so glass/wallpaper cannot change label contrast.
    static var selectionBackground: Color { background.overlay(with: selection, fraction: PickerPalette.selectionOpacity) }
    static var selectionText: Color {
        let preferred = PickerPalette.selectionText
        return preferred.contrastRatio(with: selectionBackground) >= 4.5
            ? preferred : contrastText(for: selectionBackground)
    }
    static func unreadIndicatorColor(selected: Bool) -> Color {
        let surface = selected ? selectionBackground : background
        return selection.contrastRatio(with: surface) >= 3 ? selection : contrastText(for: surface)
    }
    static var editingAccent: Color { Color(nsColor: .controlAccentColor) }
    static var background: Color { PickerPalette.background }
    static var fieldBackground: Color { PickerPalette.fieldBackground }
    static var foreground: Color { PickerPalette.foreground }
    static var secondaryText: Color { foreground.opacity(0.55) }
    /// Opaque prompt ink: AppKit's default placeholder and translucent text can
    /// become unreadable when Rex's theme differs from the system appearance.
    static var placeholderText: Color {
        let surface = background.overlay(with: fieldBackground,
                                          fraction: NSColor(fieldBackground).alphaComponent)
        let preferred = surface.overlay(with: foreground, fraction: 0.7)
        return preferred.contrastRatio(with: surface) >= 4.5
            ? preferred : contrastText(for: surface)
    }
    static var sessionText: Color {
        PickerPalette.isDark ? Color(red: 173 / 255.0, green: 208 / 255.0, blue: 173 / 255.0)
            : Color(red: 57 / 255.0, green: 96 / 255.0, blue: 57 / 255.0)
    }
    static var directoryText: Color {
        PickerPalette.isDark ? Color(red: 198 / 255.0, green: 201 / 255.0, blue: 198 / 255.0) : foreground
    }
    static var glassTint: NSColor { NSColor(background).withAlphaComponent(0.35) }
    static var hairline: NSColor { NSColor(foreground).withAlphaComponent(0.15) }

    /// Repaint the material as well as SwiftUI after an asynchronous theme load.
    static func applyPanelTheme(to material: NSView) {
        material.appearance = NSAppearance(named: PickerPalette.isDark ? .darkAqua : .aqua)
        material.layer?.borderColor = hairline.cgColor
        if #available(macOS 26.0, *), let glass = material as? NSGlassEffectView {
            glass.tintColor = PickerPalette.usesThemeTint ? glassTint : nil
        } else if material is NSVisualEffectView {
            material.layer?.backgroundColor = PickerPalette.usesThemeTint ? glassTint.cgColor : nil
        } else {
            material.layer?.backgroundColor = NSColor(background).cgColor
        }
    }

    static func panelAnimationBehavior(reduceMotion: Bool, enabled: Bool = true) -> NSWindow.AnimationBehavior {
        enabled && !reduceMotion ? .default : .none
    }

    /// Fraction of the window height the picker sits above its center, so it
    /// lands nearer eye level than the exact middle.
    static let eyeLevelLift: CGFloat = 0.1

    /// Center the picker horizontally in the invoking window (or screen),
    /// slightly above its vertical middle. Later content growth keeps the top
    /// edge pinned (see RaptorApp.resizePanel).
    static func panelFrame(in area: CGRect, height: CGFloat) -> CGRect {
        CGRect(x: area.midX - width / 2,
               y: area.midY + area.height * eyeLevelLift - height / 2,
               width: width, height: height)
    }

    /// A panel resized to `height` keeps its top edge, so the search field
    /// stays put, while it fits inside `limit` (the anchor display's visible
    /// frame). Otherwise it moves back inside; a panel taller than `limit`
    /// keeps its top, and the search field, on screen.
    static func resizedFrame(_ current: CGRect, height: CGFloat, within limit: CGRect) -> CGRect {
        CGRect(x: current.minX, y: current.maxY - height, width: current.width, height: height).fitted(inside: limit)
    }

    static func branchLines(for item: PickerItem) -> Int {
        guard let branch = item.branch else { return 1 }
        let label = branch + (item.isMain == true ? " · primary" : "")
        let font = NSFont.systemFont(ofSize: rowFontSize, weight: .medium)
        let measured = (label as NSString).size(withAttributes: [.font: font]).width
        return measured > width - 2 * rowInset - 30 ? 2 : 1
    }

    static func errorSummary(_ error: String) -> String {
        // Worktrunk prints fetch progress before the actual failure. JSON parse
        // failures after an empty switch result are secondary, not the cause.
        let lines = error.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.last { !$0.isEmpty && !$0.hasPrefix("parse wt switch:") } ?? error
    }

    static func deletionErrorSummary(_ error: String) -> String {
        if error.localizedCaseInsensitiveContains("not a git repository") { return "Not a Git repository." }
        return errorSummary(error)
    }

    static func hasDeletionSelection(_ deletion: PickerModel.SessionDeletion) -> Bool {
        deletion.plan?.worktrees?.contains(where: \.deletable) == true
            || !deletion.selectedPaths.isEmpty || deletion.preparationSelection?.isEmpty == false
    }

    static func deletionPendingStatus(_ deletion: PickerModel.SessionDeletion) -> String {
        deletion.automaticallyVerifies ? "Queued for automatic checks…" : "Waiting for verification…"
    }

    static func deletionHeight(_ deletion: PickerModel.SessionDeletion) -> CGFloat {
        let rows = Array((deletion.plan?.worktrees ?? []).prefix(5))
        let hasSelection = hasDeletionSelection(deletion)
        // Match the compact context, rows and footer; additional rows scroll.
        var content: CGFloat = 20 + 14
        if !rows.isEmpty {
            content += 10
            for row in rows {
                content += row.branch.isEmpty ? 30 : 47
                if let error = row.error {
                    content += deletionErrorSummary(error) == "Not a Git repository." ? 17 : 31
                } else if deletion.checkingPath == row.path || !row.isChecked || row.needsForce == true
                    || deletion.deletedPaths.contains(row.path)
                    || row.deletable {
                    content += 17
                }
            }
            content += CGFloat(rows.count - 1)
        }
        if deletion.plan != nil {
            if hasSelection { content += 30 }
            content += 24
        }
        if deletion.forceWarningCount > 0 { content += 40 }
        if deletion.phase == .forceConfirm { content += 38 }
        if deletion.error != nil { content += 52 }
        if (deletion.plan == nil && deletion.phase == .loading) || deletion.phase == .deleting { content += 30 }
        return min(max(searchHeight + (content + 39) * scale, 180), availableHeight)
    }

    /// Visible height of the display the panel is anchored to (the Rex
    /// window's display); the app sets it when it places the panel.
    static var anchorVisibleHeight: CGFloat?

    /// The tallest the panel may be, so all of it fits on its display.
    static var availableHeight: CGFloat {
        max((anchorVisibleHeight ?? NSScreen.main?.visibleFrame.height ?? 800) - topInset - 24, 180)
    }

    /// The panel height: its content, capped to the anchor display.
    static func height(for model: PickerModel) -> CGFloat {
        min(contentHeight(for: model), availableHeight)
    }

    /// True when the content is taller than the display allows, so forms scroll.
    static func isCapped(_ model: PickerModel) -> Bool {
        contentHeight(for: model) > availableHeight
    }

    static func contentHeight(for model: PickerModel) -> CGFloat {
        if let deletion = model.sessionDeletion { return deletionHeight(deletion) }
        if model.shortcutsPresented {
            return min(594 * scale, availableHeight)
        }
        if model.page == .pr {
            // Status is available once GitHub metadata resolves; progress gets
            // a separate row only while an operation is in flight.
            let state: CGFloat = model.pullRequest?.state?.isEmpty == false ? 24 : 0
            return (276 + state + (model.prStage == nil ? 0 : 24)
                + (model.error == nil && model.notice == nil ? 0 : 32)) * scale
        }
        if model.page == .create {
            let validation: CGFloat = !model.branch.isEmpty && model.previewReady && model.validationError != nil ? 24 : 0
            // A separate, always-visible agent section: heading and three rows.
            let agent: CGFloat = model.createdPath == nil ? 142 : 0
            return createHeight + (agent + validation + (model.error == nil && model.notice == nil ? 0 : 32)) * scale
        }
        let rowHeight = model.view == .agents ? Self.agentRowHeight : (model.page == .worktrees ? Self.worktreeRowHeight : Self.rowHeight)
        // Reserve the list footprint before the first backend response arrives.
        let rowCount = model.loading && model.items.isEmpty ? maxVisibleRows : min(max(model.items.count, 2), maxVisibleRows)
        let rows = CGFloat(rowCount)
        let status: CGFloat = (model.error == nil && model.notice == nil ? 0 : 32) * scale
        let detail = model.view == .sessions && model.page == .worktrees ? selectedPathHeight : 0
        let wrappedRow = model.view == .sessions && model.page == .worktrees && model.selected.map({ branchLines(for: $0) > 1 }) == true ? rowHeight : 0
        let groupCount = model.view == .agents ? model.agentSections.count : 0
        let hostHeaders = model.listHeaders
        // Folder headers follow other rows, so each carries its top spacing
        // unless it opens the list.
        let hostSpacing = hostHeaders.count - (model.items.first.map { hostHeaders[$0.id] != nil } == true ? 1 : 0)
        let groups = CGFloat(groupCount) * agentGroupHeight + CGFloat(max(groupCount - 1, 0)) * agentGroupSpacing
            + CGFloat(hostHeaders.count) * agentGroupHeight + CGFloat(hostSpacing) * agentGroupSpacing
        let content = searchHeight + rows * rowHeight + groups + wrappedRow
            + 8 * scale + detail + footerHeight + status
        return min(content, availableHeight)
    }
}

extension CGRect {
    /// Move this frame inside `limit`, whether or not it overlaps it now. When
    /// it is larger than `limit`, its top and left edges win.
    func fitted(inside limit: CGRect) -> CGRect {
        var origin = self.origin
        // Never taller than the display: keep the top, give up the bottom.
        let height = min(self.height, limit.height)
        origin.y = maxY - height
        if origin.x + width > limit.maxX { origin.x = limit.maxX - width }
        if origin.x < limit.minX { origin.x = limit.minX }
        if origin.y < limit.minY { origin.y = limit.minY }
        if origin.y + height > limit.maxY { origin.y = limit.maxY - height }
        return CGRect(x: origin.x, y: origin.y, width: width, height: height)
    }
}

private struct RexPanelBackground: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        // Popover surfaces only. The main panel's glass material lives in the
        // window (RaptorApp.makeContent) — PickerView itself stays transparent
        // so the system glass shows through.
        content
            .preferredColorScheme(PickerPalette.isDark ? .dark : .light)
            .background(PickerStyle.background)
            .clipShape(RoundedRectangle(cornerRadius: PickerStyle.radius))
            .overlay(RoundedRectangle(cornerRadius: PickerStyle.radius).strokeBorder(PickerPalette.stroke))
    }
}

extension View {
    func pickerGlass() -> some View { modifier(RexPanelBackground()) }

    /// Draw outside the native field: AppKit can replace prompt attributes when
    /// its field editor gains focus or the window's appearance changes.
    func pickerPlaceholder(_ prompt: String, when empty: Bool) -> some View {
        overlay(alignment: .leading) {
            if empty {
                Text(prompt)
                    .foregroundStyle(PickerStyle.placeholderText)
                    .lineLimit(1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}
