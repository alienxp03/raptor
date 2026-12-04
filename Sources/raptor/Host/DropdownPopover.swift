import SwiftUI

/// One keyboard contract for every dropdown: Return, keypad Enter, and Space
/// choose the highlighted row; arrows move; Escape dismisses.
enum DropdownKeys {
    static let keypadEnter = KeyEquivalent("\u{3}")
    static let choose: Set<KeyEquivalent> = [.return, keypadEnter, .space]
}

/// The shared row for every dropdown list: highlight, checkmark on the current value.
struct DropdownRow: View {
    let label: String
    var detail: String? = nil
    var monospaced = false
    let isSelected: Bool
    let isCurrent: Bool
    let action: () -> Void

    var body: some View {
        let text = isSelected ? PickerStyle.selectionText : PickerStyle.foreground
        return Button(action: action) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(label)
                        .font(.system(size: PickerStyle.rowFontSize, weight: isSelected ? .medium : .regular,
                                      design: monospaced ? .monospaced : .default))
                        .lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(text)
                    if let detail, !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: PickerStyle.scaled(10)))
                            .foregroundStyle(text.opacity(0.55))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if isCurrent {
                    Image(systemName: "checkmark")
                        .font(.system(size: PickerStyle.scaled(10), weight: .semibold))
                        .foregroundStyle(text.opacity(0.6))
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, PickerStyle.rowInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: DropdownRow.height(hasDetail: detail?.isEmpty == false))
            .background {
                if isSelected { RoundedRectangle(cornerRadius: 9).fill(PickerStyle.selectionBackground) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityValue(isSelected ? "Selected" : "")
    }

    static func height(hasDetail: Bool) -> CGFloat { PickerStyle.rowHeight + (hasDetail ? 10 : 0) }
}

/// The shared list popover for Open in, Agent, Model, and Reasoning.
@MainActor
struct DropdownPopover: View {
    struct Option: Identifiable {
        let id: String
        let label: String
        var detail: String? = nil

        init(id: String, label: String? = nil, detail: String? = nil) {
            self.id = id
            self.label = label ?? id
            self.detail = detail
        }
    }

    let options: [Option]
    let current: String
    var emptyMessage = ""
    var monospaced = false
    var identifier = "dropdown"
    var optionIdentifier = "dropdown-option"
    let choose: @MainActor (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selected: String
    @FocusState private var keyboardFocused: Bool

    init(options: [Option], current: String, emptyMessage: String = "", monospaced: Bool = false,
         identifier: String = "dropdown", optionIdentifier: String = "dropdown-option",
         choose: @escaping @MainActor (String) -> Void) {
        self.options = options
        self.current = current
        self.emptyMessage = emptyMessage
        self.monospaced = monospaced
        self.identifier = identifier
        self.optionIdentifier = optionIdentifier
        self.choose = choose
        _selected = State(initialValue: options.contains(where: { $0.id == current }) ? current : (options.first?.id ?? ""))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if options.isEmpty {
                Text(emptyMessage)
                    .foregroundStyle(PickerStyle.secondaryText)
                    .padding(.horizontal, PickerStyle.rowInset)
                    .frame(maxWidth: .infinity, minHeight: PickerStyle.rowHeight, alignment: .leading)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(options) { option in
                                DropdownRow(label: option.label, detail: option.detail, monospaced: monospaced,
                                            isSelected: selected == option.id, isCurrent: option.id == current) {
                                    accept(option.id)
                                }
                                .onHover { if $0 { selected = option.id } }
                                .accessibilityIdentifier("\(optionIdentifier):\(option.id)")
                                .id(option.id)
                            }
                        }
                    }
                    .frame(height: min(options.reduce(CGFloat.zero) {
                        $0 + DropdownRow.height(hasDetail: $1.detail?.isEmpty == false)
                    }, 300))
                    .onChange(of: selected, initial: true) { _, id in proxy.scrollTo(id) }
                }
            }
        }
        .font(.system(size: PickerStyle.bodyFontSize))
        .padding(.horizontal, PickerStyle.listInset)
        .padding(.vertical, 4)
        .frame(width: PickerStyle.dropdownWidth)
        .pickerGlass()
        .tint(PickerStyle.selection)
        .focusable()
        .focused($keyboardFocused)
        .focusEffectDisabled()
        .task {
            await Task.yield()
            guard !Task.isCancelled else { return }
            keyboardFocused = true
        }
        .onKeyPress(keys: DropdownKeys.choose.union([.upArrow, .downArrow, .escape]),
                    phases: [.down, .repeat], action: handleKey)
        .accessibilityIdentifier(identifier)
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        switch press.key {
        case .upArrow: move(-1)
        case .downArrow: move(1)
        case .escape:
            if press.phase == .down { dismiss() }
        default:
            // Return, keypad Enter, Space. Never let them reach the form beneath.
            if press.phase == .down { accept(selected) }
        }
        return .handled
    }

    private func move(_ delta: Int) {
        guard !options.isEmpty else { return }
        let index = options.firstIndex(where: { $0.id == selected }) ?? (delta < 0 ? options.count : -1)
        selected = options[min(max(index + delta, 0), options.count - 1)].id
    }

    private func accept(_ id: String) {
        guard options.contains(where: { $0.id == id }) else { return }
        selected = id
        choose(id)
        dismiss()
    }
}
