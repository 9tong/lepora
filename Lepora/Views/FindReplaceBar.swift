import SwiftUI
import AppKit

/// AppKit-backed search field that deterministically claims `firstResponder` from `WKWebView`
/// on initial appear and on every repeated `⌘F` trigger.
private struct AutoFocusFindField: NSViewRepresentable {
    @Binding var text: String
    let focusTrigger: Int
    let onSubmit: (Bool) -> Void
    let onCancel: () -> Void

    final class FocusAwareTextField: NSTextField {
        var pendingFocusSelectAll = true

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            requestFocus(selectAll: pendingFocusSelectAll)
        }

        func requestFocus(selectAll: Bool) {
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window else { return }
                if window.firstResponder !== self && window.firstResponder !== self.currentEditor() {
                    window.makeFirstResponder(self)
                }
                if selectAll {
                    self.currentEditor()?.selectAll(nil)
                }
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: AutoFocusFindField
        var lastFocusTrigger: Int

        init(_ parent: AutoFocusFindField) {
            self.parent = parent
            self.lastFocusTrigger = parent.focusTrigger
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            if parent.text != field.stringValue {
                parent.text = field.stringValue
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if textView.hasMarkedText() {
                return false
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                let isShift = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
                parent.onSubmit(isShift)
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.onCancel()
                return true
            }
            return false
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> FocusAwareTextField {
        let field = FocusAwareTextField()
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 12.5)
        field.placeholderString = "查找内容…"
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingHead
        field.stringValue = text
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ nsView: FocusAwareTextField, context: Context) {
        context.coordinator.parent = self
        let hasMarkedText = (nsView.currentEditor() as? NSTextView)?.hasMarkedText() ?? false
        if !hasMarkedText && nsView.stringValue != text {
            nsView.stringValue = text
        }
        if context.coordinator.lastFocusTrigger != focusTrigger {
            context.coordinator.lastFocusTrigger = focusTrigger
            nsView.requestFocus(selectAll: true)
        }
    }
}

struct FindReplaceBar: View {
    @Bindable var session: DocumentSession
    @State private var showReplace: Bool = false

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        showReplace.toggle()
                    }
                } label: {
                    Image(systemName: showReplace ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)

                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)

                AutoFocusFindField(
                    text: $session.findQuery,
                    focusTrigger: session.findFocusTrigger,
                    onSubmit: { isShift in
                        session.performFind(direction: isShift ? "prev" : "next")
                    },
                    onCancel: {
                        session.closeFindBar()
                    }
                )
                .frame(height: 18)
                .onChange(of: session.findQuery) {
                    session.performFind(direction: "current")
                }

                if !session.findQuery.isEmpty {
                    Text(session.findTotalCount > 0 ? "\(session.findCurrentIndex)/\(session.findTotalCount)" : "0/0")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(session.findTotalCount > 0 ? Color.secondary : Color.red.opacity(0.8))
                        .monospacedDigit()
                }

                Button {
                    session.findCaseSensitive.toggle()
                    session.performFind(direction: "current")
                } label: {
                    Text("Aa")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(session.findCaseSensitive ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 5))
                        .foregroundStyle(session.findCaseSensitive ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)
                .help("区分大小写")

                Button {
                    session.performFind(direction: "prev")
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)

                Button {
                    session.performFind(direction: "next")
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)

                Button {
                    session.closeFindBar()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
            }

            if showReplace {
                HStack(spacing: 6) {
                    Spacer().frame(width: 18)
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)

                    TextField("替换为…", text: $session.replaceQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .onSubmit {
                            session.performReplaceCurrent()
                        }

                    Button("替换") {
                        session.performReplaceCurrent()
                    }
                    .buttonStyle(.glass)
                    .controlSize(.mini)

                    Button("全部") {
                        session.performReplaceAll()
                    }
                    .buttonStyle(.glass)
                    .controlSize(.mini)
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(width: 340)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 20, y: 8)
        .onExitCommand {
            if (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true {
                return
            }
            session.closeFindBar()
        }
    }
}
