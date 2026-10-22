//
//  MenuComponents.swift
//  Notcher
//
//  Shared building blocks for the menu.
//
//  Every settings page is assembled from these, so spacing, hit targets, and
//  label alignment are identical everywhere instead of being re-specified — and
//  re-invented — in each module.
//

import SwiftUI

enum MenuMetrics {
    /// The popover never changes size. Both dimensions are fixed so no content
    /// change can cause the window to resize, which is what made the old menu
    /// jump.
    static let width: CGFloat = 320
    static let height: CGFloat = 392

    static let horizontalPadding: CGFloat = 14
    static let controlWidth: CGFloat = 148
    static let rowSpacing: CGFloat = 14
}

// MARK: - Page scaffolding

/// A settings page: a title bar with a back button, then scrollable content.
///
/// The scroll view is what allows a fixed-height popover to hold pages of
/// differing length — long content scrolls internally rather than growing the
/// window.
struct MenuPageLayout<Content: View>: View {
    let title: String
    var onBack: (() -> Void)?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                if let onBack {
                    Button(action: onBack) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Back")
                }

                Text(title)
                    .font(.system(size: 13, weight: .semibold))

                Spacer()
            }
            .padding(.horizontal, MenuMetrics.horizontalPadding - 4)
            .padding(.top, 12)
            .padding(.bottom, 8)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: MenuMetrics.rowSpacing) {
                    content
                }
                .padding(.horizontal, MenuMetrics.horizontalPadding)
                .padding(.vertical, 14)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(width: MenuMetrics.width, height: MenuMetrics.height)
    }
}

/// A titled group of related controls.
struct MenuSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
                .tracking(0.4)

            VStack(alignment: .leading, spacing: 10) {
                content
            }
        }
    }
}

// MARK: - Controls

/// A label on the left, a control of fixed width on the right.
/// Fixed width is what keeps every control edge aligned down the page.
struct MenuRow<Control: View>: View {
    let label: String
    @ViewBuilder let control: Control

    init(_ label: String, @ViewBuilder control: () -> Control) {
        self.label = label
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 12))
            Spacer(minLength: 8)
            control
                .labelsHidden()
                .frame(width: MenuMetrics.controlWidth, alignment: .trailing)
        }
    }
}

/// A full-width checkbox whose entire row is clickable, not just the box.
struct MenuToggle: View {
    let label: String
    @Binding var isOn: Bool
    var help: String?

    var body: some View {
        Toggle(isOn: $isOn) {
            Text(label).font(.system(size: 12))
        }
        .toggleStyle(.checkbox)
        .help(help ?? "")
    }
}

/// A tappable action row with an icon.
struct MenuActionRow: View {
    let label: String
    let icon: String
    var tint: Color = .accentColor
    var isDestructive = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12))
                    .frame(width: 16)
                Text(label)
                    .font(.system(size: 12))
                Spacer(minLength: 0)
            }
            .foregroundStyle(isDestructive ? Color.red : tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovered ? Color.primary.opacity(0.07) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

/// Explanatory text under a control.
struct MenuFootnote: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 10))
            .foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
