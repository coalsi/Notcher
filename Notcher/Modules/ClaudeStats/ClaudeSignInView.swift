//
//  ClaudeSignInView.swift
//  Notcher
//
//  Manual session-key entry for claude.ai.
//
//  The key is written straight to the Keychain and never to UserDefaults.
//

import SwiftUI
import AppKit

struct ClaudeSignInView: View {
    let manager: ClaudeUsageManager
    let onComplete: () -> Void

    @State private var sessionKey = ""

    private var trimmedKey: String {
        sessionKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: "key.fill")
                    .font(.title2)
                    .foregroundColor(.orange)
                Text("Connect to Claude")
                    .font(.title2.weight(.semibold))
                Spacer()
            }

            VStack(alignment: .leading, spacing: 12) {
                Text("Notcher reads your usage using your claude.ai session key.")
                    .font(.subheadline)

                VStack(alignment: .leading, spacing: 6) {
                    step(1, "Open claude.ai in Safari and sign in.")
                    step(2, "Safari → Settings → Privacy → Manage Website Data.")
                    step(3, "Search for “claude.ai” and click Details.")
                    step(4, "Copy the value of the cookie named “sessionKey”.")
                }

                Button {
                    if let url = URL(string: "https://claude.ai") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label("Open claude.ai in Safari", systemImage: "safari")
                }
                .buttonStyle(.link)
            }
            .padding()
            .background(Color.secondary.opacity(0.1))
            .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 6) {
                Text("Session key")
                    .font(.subheadline.weight(.medium))
                SecureField("sk-ant-sid…", text: $sessionKey)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .onSubmit(connect)
                Text("Stored in your macOS Keychain.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            HStack {
                Button("Cancel", action: onComplete)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Connect", action: connect)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(trimmedKey.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 480, height: 460)
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(number).")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 18, alignment: .trailing)
            Text(text).font(.subheadline)
        }
    }

    private func connect() {
        guard !trimmedKey.isEmpty else { return }
        manager.signIn(sessionKey: trimmedKey)
        onComplete()
    }
}

// MARK: - Window

@MainActor
final class ClaudeSignInWindow {
    static let shared = ClaudeSignInWindow()

    private var windowController: NSWindowController?

    private init() {}

    func show(manager: ClaudeUsageManager) {
        close()

        let view = ClaudeSignInView(manager: manager) { [weak self] in
            self?.close()
        }

        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = "Connect to Claude"
        window.styleMask = [.titled, .closable]
        window.setContentSize(NSSize(width: 480, height: 460))
        window.center()
        window.isReleasedWhenClosed = false

        windowController = NSWindowController(window: window)
        windowController?.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() {
        windowController?.close()
        windowController = nil
    }
}
