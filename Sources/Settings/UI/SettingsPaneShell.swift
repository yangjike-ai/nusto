// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as
// published by the Free Software Foundation, either version 3 of the
// License, or (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU
// Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program. If not, see <https://www.gnu.org/licenses/>.

import AppKit
import SwiftUI

/// Settings-only materials. macOS 26+ keeps the window background inside the
/// layer tree (a faint dark fill) so .glassEffect cards can sample it; older
/// systems fall back to the behind-window material. Cards add a restrained
/// tint for text contrast.
enum SettingsGlass {
    static let cardTint = Color(hex: 0x172235).opacity(0.08)
    static let searchTint = Color(hex: 0x07101b).opacity(0.16)
    static let insetTint = Color(hex: 0x060b13).opacity(0.30)
    static let selectionTint = Palette.cyan.opacity(0.10)
    static let solidCard = Color(hex: 0x182132)
    static let badgeForeground = Color(hex: 0x09111b)
    static let secondaryText = Color(hex: 0xa2add0)
    static let edge = Color.white.opacity(0.16)
    static let edgeStrong = Color.white.opacity(0.24)
}

struct SettingsGlassWindowBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            if reduceTransparency {
                Palette.background
            } else if #available(macOS 26.0, *) {
                // Frosted blur of whatever is behind the window (desktop /
                // other windows), plus a faint dark fill inside the layer
                // tree so .glassEffect cards have something local to sample.
                // A bare fill was too transparent — text behind the window
                // stayed readable and hurt legibility.
                VisualEffect(material: .hudWindow, blending: .behindWindow)
                Color.black.opacity(0.2)
            } else {
                VisualEffect(material: .underWindowBackground, blending: .behindWindow)
            }
        }
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.white.opacity(reduceTransparency ? 0.08 : 0.16))
                .frame(height: 0.5)
        }
    }
}

struct SettingsGlassSidebarBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            if reduceTransparency {
                Color(hex: 0x101824)
            } else if #available(macOS 26.0, *) {
                Color.black.opacity(0.25)
            } else {
                VisualEffect(material: .sidebar, blending: .withinWindow)
            }
        }
    }
}

private struct SettingsGlassPaneHeaderBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            if reduceTransparency {
                Color(hex: 0x111a28)
            } else {
                Color.clear
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)
        }
    }
}

private struct SettingsGlassSurfaceModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    let cornerRadius: CGFloat
    let tint: Color

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if reduceTransparency {
            content
                .background(shape.fill(SettingsGlass.solidCard))
                .overlay(shape.strokeBorder(SettingsGlass.edgeStrong, lineWidth: 1))
        } else if #available(macOS 26.0, *) {
            content
                .glassEffect(.clear.tint(tint), in: shape)
                .overlay(
                    shape.strokeBorder(
                        contrast == .increased ? SettingsGlass.edgeStrong : SettingsGlass.edge,
                        lineWidth: 1
                    )
                )
                .shadow(color: .black.opacity(0.12), radius: 18, y: 10)
        } else {
            content
                .background {
                    ZStack {
                        VisualEffect(material: .hudWindow, blending: .withinWindow)
                        tint
                    }
                }
                .clipShape(shape)
                .overlay(
                    shape.strokeBorder(
                        contrast == .increased ? SettingsGlass.edgeStrong : SettingsGlass.edge,
                        lineWidth: 1
                    )
                )
                .shadow(color: .black.opacity(0.12), radius: 18, y: 10)
        }
    }
}

private struct SettingsInsetSurfaceModifier: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast

    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(shape.fill(SettingsGlass.insetTint))
            .overlay(
                shape.strokeBorder(
                    contrast == .increased ? SettingsGlass.edgeStrong : Color.white.opacity(0.08),
                    lineWidth: 1
                )
            )
    }
}

extension View {
    func settingsGlassSurface(
        cornerRadius: CGFloat = 14,
        tint: Color = SettingsGlass.cardTint
    ) -> some View {
        modifier(SettingsGlassSurfaceModifier(cornerRadius: cornerRadius, tint: tint))
    }

    func settingsInsetSurface(cornerRadius: CGFloat = 10) -> some View {
        modifier(SettingsInsetSurfaceModifier(cornerRadius: cornerRadius))
    }
}

struct SettingsActionButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, danger }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    let kind: Kind

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(foreground)
            .padding(.horizontal, 14)
            .frame(minHeight: 32)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(background.opacity(configuration.isPressed ? 0.72 : 1))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(border, lineWidth: 1)
            )
            .shadow(
                color: kind == .primary ? Palette.cyan.opacity(0.20) : .clear,
                radius: 12,
                y: 6
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .opacity(isEnabled ? 1 : 0.42)
            .animation(
                reduceMotion ? nil : .easeOut(duration: 0.12),
                value: configuration.isPressed
            )
    }

    private var foreground: Color {
        switch kind {
        case .primary: SettingsGlass.badgeForeground
        case .secondary: Palette.foreground
        case .danger: Palette.alertRed
        }
    }

    private var background: Color {
        switch kind {
        case .primary: Palette.cyan
        case .secondary: Color.white.opacity(0.07)
        case .danger: Palette.alertRed.opacity(0.07)
        }
    }

    private var border: Color {
        switch kind {
        case .primary: Color.white.opacity(0.32)
        case .secondary: Color.white.opacity(0.12)
        case .danger: Palette.alertRed.opacity(0.24)
        }
    }
}

/// Common header + ScrollView around a stack of settings sections / cards.
/// Spacing 18 between top-level children matches the section→section gap;
/// cards inside a `SettingsSection` remain visually separate at 12pt.
struct SettingsPaneShell<Content: View>: View {
    let title: String
    let subtitle: String?
    @ViewBuilder let content: () -> Content

    init(
        title: String,
        subtitle: String? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.content = content
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 14) {
                Capsule()
                    .fill(Palette.cyan)
                    .frame(width: 3, height: 26)
                    .shadow(color: Palette.cyan.opacity(0.55), radius: 7)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .foregroundColor(Palette.foreground)
                    if let subtitle {
                        Text(subtitle)
                            .font(Typography.tag)
                            .foregroundColor(SettingsGlass.secondaryText)
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 30)
            .padding(.vertical, 18)
            .background(SettingsGlassPaneHeaderBackground())

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    content()
                }
                .padding(.horizontal, 30)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }
}

/// Group of related cards under a small uppercase section header.
/// Use to break panes into themed groups (e.g. "Background", "Theme").
struct SettingsSection<Content: View>: View {
    let label: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label.uppercased())
                .font(Typography.sectionLabel)
                .foregroundColor(SettingsGlass.secondaryText)
                .tracking(LetterSpacing.sectionLabel)
            VStack(alignment: .leading, spacing: 12) { content() }
        }
    }
}

/// One labeled card. Default form: just label + content. Pass `trailing` to
/// put accessory views (buttons, status pills) right-aligned on the label row.
struct SettingsRowCard<Content: View, Trailing: View>: View {
    let label: String
    @ViewBuilder let content: () -> Content
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Text(label.uppercased())
                    .font(Typography.tag)
                    .foregroundColor(SettingsGlass.secondaryText)
                    .tracking(LetterSpacing.sectionLabel)
                Spacer()
                trailing()
            }
            content()
        }
        .padding(15)
        .settingsGlassSurface()
    }
}

extension SettingsRowCard where Trailing == EmptyView {
    init(label: String, @ViewBuilder content: @escaping () -> Content) {
        self.label = label
        self.content = content
        self.trailing = { EmptyView() }
    }
}

/// AppKit text view backing the settings editors. It owns Edit-menu key
/// equivalents because SwiftUI's Settings scene does not reliably forward
/// them to the first responder.
final class NustoSettingsTextView: NSTextView {
    enum EditCommand: Equatable {
        case paste, cut, copy, selectAll, undo, redo
    }

    fileprivate var isApplyingExternalTextChange = false

    static func editCommand(for event: NSEvent) -> EditCommand? {
        guard event.type == .keyDown else { return nil }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased()

        switch (modifiers, key) {
        case (.command, "v"): return .paste
        case (.command, "x"): return .cut
        case (.command, "c"): return .copy
        case (.command, "a"): return .selectAll
        case (.command, "z"): return .undo
        case ([.command, .shift], "z"): return .redo
        default: return nil
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self,
              let command = Self.editCommand(for: event) else {
            return super.performKeyEquivalent(with: event)
        }

        switch command {
        case .paste: paste(nil)
        case .cut: cut(nil)
        case .copy: copy(nil)
        case .selectAll: selectAll(nil)
        case .undo: undoManager?.undo()
        case .redo: undoManager?.redo()
        }
        return true
    }
}

/// SwiftUI bridge for the settings' multi-line plain-text editors.
struct SettingsTextEditor: NSViewRepresentable {
    @Binding var text: String
    var isEnabled = true

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true

        let textView = NustoSettingsTextView(frame: .zero)
        textView.delegate = context.coordinator
        textView.string = text
        textView.isRichText = false
        textView.allowsUndo = true
        Self.setEditingEnabled(textView, isEnabled: isEnabled)
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textColor = NSColor(red: 192 / 255, green: 202 / 255, blue: 245 / 255, alpha: 1)
        textView.drawsBackground = false
        textView.minSize = .zero
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.containerSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 8, height: 8)

        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.text = $text
        guard let textView = scrollView.documentView as? NustoSettingsTextView else { return }
        Self.setEditingEnabled(textView, isEnabled: isEnabled)
        Self.update(textView: textView, text: text)
    }

    static func setEditingEnabled(_ textView: NSTextView, isEnabled: Bool) {
        textView.isEditable = isEnabled
        textView.isSelectable = true
    }

    static func update(textView: NSTextView, text: String) {
        replace(textView: textView, text: text, selection: textView.selectedRange())
    }

    private static func replace(textView: NSTextView, text: String, selection: NSRange) {
        guard textView.string != text else { return }

        let previousText = textView.string
        let previousSelection = textView.selectedRange()
        let range = NSRange(location: 0, length: (textView.string as NSString).length)
        let settingsTextView = textView as? NustoSettingsTextView
        settingsTextView?.isApplyingExternalTextChange = true
        defer {
            settingsTextView?.isApplyingExternalTextChange = false
            (textView.delegate as? Coordinator)?.synchronizeBinding(from: textView)
        }
        textView.breakUndoCoalescing()
        textView.textStorage?.replaceCharacters(in: range, with: text)
        textView.didChangeText()
        textView.breakUndoCoalescing()
        textView.setSelectedRange(clamped(selection, for: text))
        textView.undoManager?.registerUndo(withTarget: textView) { target in
            replace(textView: target, text: previousText, selection: previousSelection)
        }
    }

    private static func clamped(_ selection: NSRange, for text: String) -> NSRange {
        let textLength = (text as NSString).length
        let location = min(selection.location, textLength)
        return NSRange(location: location, length: min(selection.length, textLength - location))
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            if let settingsTextView = textView as? NustoSettingsTextView,
               settingsTextView.isApplyingExternalTextChange {
                return
            }
            synchronizeBinding(from: textView)
        }

        fileprivate func synchronizeBinding(from textView: NSTextView) {
            guard text.wrappedValue != textView.string else { return }
            text.wrappedValue = textView.string
        }
    }
}

/// Multi-line monospaced JSON-style editor used by Shortcuts and Terminal panes.
/// Save / Reset live in the card header (top-right) so the editor itself is the
/// dominant visual element.
struct JSONEditorCard: View {
    let label: String
    let placeholder: String
    @Binding var text: String
    @Binding var saveError: String?
    let onSave: () -> Void
    let onResetDefaults: () -> Void
    let isSaveDisabled: Bool
    let onClear: (() -> Void)?
    let onReload: (() -> Void)?
    let isReloadDisabled: Bool
    let isEditorDisabled: Bool

    init(
        label: String,
        placeholder: String,
        text: Binding<String>,
        saveError: Binding<String?>,
        onSave: @escaping () -> Void,
        onResetDefaults: @escaping () -> Void,
        isSaveDisabled: Bool,
        onClear: (() -> Void)? = nil,
        onReload: (() -> Void)? = nil,
        isReloadDisabled: Bool = false,
        isEditorDisabled: Bool = false
    ) {
        self.label = label
        self.placeholder = placeholder
        _text = text
        _saveError = saveError
        self.onSave = onSave
        self.onResetDefaults = onResetDefaults
        self.isSaveDisabled = isSaveDisabled
        self.onClear = onClear
        self.onReload = onReload
        self.isReloadDisabled = isReloadDisabled
        self.isEditorDisabled = isEditorDisabled
    }

    var body: some View {
        SettingsRowCard(label: label, content: {
            VStack(alignment: .leading, spacing: 8) {
                SettingsTextEditor(text: $text, isEnabled: !isEditorDisabled)
                    .frame(minHeight: 220)
                    .padding(8)
                    .settingsInsetSurface()
                    .disabled(isEditorDisabled)
                if let err = saveError {
                    Text(err)
                        .font(Typography.tag)
                        .foregroundColor(Color(red: 1.0, green: 0.45, blue: 0.45))
                }
                Text(placeholder)
                    .font(Typography.tag)
                    .foregroundColor(SettingsGlass.secondaryText)
            }
        }, trailing: {
            HStack(spacing: 4) {
                if let onReload {
                    Button(String(localized: "settings.editor.reload")) { onReload() }
                        .disabled(isReloadDisabled)
                }
                if let onClear {
                    Button(String(localized: "settings.editor.clear")) { onClear() }
                        .disabled(isEditorDisabled)
                }
                Button(String(localized: "settings.editor.reset")) { onResetDefaults() }
                    .disabled(isEditorDisabled)
                Button(String(localized: "settings.editor.save")) { onSave() }
                    .disabled(isSaveDisabled)
            }
            .buttonStyle(.borderless)
            .foregroundColor(Palette.cyan)
            .font(Typography.tag)
            .tracking(LetterSpacing.tag)
        })
    }
}
