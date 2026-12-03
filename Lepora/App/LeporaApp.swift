import SwiftUI
import AppKit

@MainActor
final class LeporaAppDelegate: NSObject, NSApplicationDelegate {
    var pendingURLs: [URL] = []
    var onOpenURLs: (([URL]) -> Void)?
    var onReopenMainWindow: (() -> Void)?
    var onBeforeTerminateCheck: (() -> Void)?
    var hasUnsavedDocuments: (() -> [DocumentTab])?
    var onWillTerminate: (() -> Void)?
    private var isAwaitingTerminationReply = false

    func application(_ application: NSApplication, open urls: [URL]) {
        bringMainWindowToFront(application)
        if let handler = onOpenURLs {
            handler(urls)
        } else {
            pendingURLs.append(contentsOf: urls)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            bringMainWindowToFront(sender)
        }
        return true
    }

    private func bringMainWindowToFront(_ application: NSApplication) {
        application.activate(ignoringOtherApps: true)
        if let mainWindow = application.windows.first(where: { win in
            !(win is NSPanel) &&
            win.identifier?.rawValue.contains("Settings") != true &&
            win.title != "设置" &&
            win.styleMask.contains(.resizable)
        }) {
            if mainWindow.isMiniaturized {
                mainWindow.deminiaturize(nil)
            }
            mainWindow.makeKeyAndOrderFront(nil)
        } else {
            onReopenMainWindow?()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        onWillTerminate?()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        onBeforeTerminateCheck?()
        let dirtyTabs = hasUnsavedDocuments?() ?? []
        guard !dirtyTabs.isEmpty else {
            onWillTerminate?()
            return .terminateNow
        }

        if isAwaitingTerminationReply {
            return .terminateLater
        }
        isAwaitingTerminationReply = true

        let names = dirtyTabs.prefix(3).map(\.title).joined(separator: "、")
        let suffix = dirtyTabs.count > 3 ? " 等 \(dirtyTabs.count) 篇文档" : ""
        let infoText = "“\(names)”\(suffix)尚未保存，确定要退出 Lepora 吗？"

        // Use non-blocking `.terminateLater` + sheet/async presentation so AppKit never stalls
        // inside a synchronous nested `runModal()` during termination or active UpdateCycle flushes.
        DispatchQueue.main.async { [weak self, weak sender] in
            guard let self, let sender else {
                NSApplication.shared.reply(toApplicationShouldTerminate: true)
                return
            }
            sender.activate(ignoringOtherApps: true)

            let alert = NSAlert()
            alert.messageText = "仍有未保存的文档"
            alert.informativeText = infoText
            alert.alertStyle = .warning
            alert.addButton(withTitle: "取消退出")
            alert.addButton(withTitle: "直接退出")

            let hostWindow = [sender.keyWindow, sender.mainWindow]
                .compactMap { $0 }
                .first { !($0 is NSPanel) && $0.isVisible }

            if let hostWindow {
                alert.beginSheetModal(for: hostWindow) { [weak self] response in
                    let shouldQuit = (response == .alertSecondButtonReturn)
                    if shouldQuit {
                        self?.onWillTerminate?()
                    }
                    self?.isAwaitingTerminationReply = false
                    NSApplication.shared.reply(toApplicationShouldTerminate: shouldQuit)
                }
            } else {
                let response = alert.runModal()
                let shouldQuit = (response == .alertSecondButtonReturn)
                if shouldQuit {
                    self.onWillTerminate?()
                }
                self.isAwaitingTerminationReply = false
                sender.reply(toApplicationShouldTerminate: shouldQuit)
            }
        }

        return .terminateLater
    }
}

private struct MainWindowHost: View {
    @Bindable var session: DocumentSession
    @Bindable var settings: AppSettings
    let appDelegate: LeporaAppDelegate
    let onConfigureWindowAppearance: () -> Void

    @Environment(\.openWindow) private var openWindow

    var body: some View {
        MainWorkspaceView(session: session, settings: settings)
            .frame(minWidth: 780, minHeight: 540)
            .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
            .onAppear {
                onConfigureWindowAppearance()
                LeporaApp.syncAppearance(for: settings.theme)
                LeporaApp.syncDockIcon(for: settings.theme)
                appDelegate.onReopenMainWindow = {
                    openWindow(id: "main")
                }
                appDelegate.onBeforeTerminateCheck = {
                    session.flushAutoSaveNamedTabsSynchronously()
                }
                appDelegate.hasUnsavedDocuments = {
                    session.unsavedTabsRequiringQuitConfirmation()
                }
                appDelegate.onWillTerminate = {
                    session.prepareForTermination()
                }
                appDelegate.onOpenURLs = { urls in
                    for url in urls {
                        session.openURL(url)
                    }
                }
                if !appDelegate.pendingURLs.isEmpty {
                    let urls = appDelegate.pendingURLs
                    appDelegate.pendingURLs.removeAll()
                    for url in urls {
                        session.openURL(url)
                    }
                }
                // Silently warm up reusable NSOpenPanel right after first paint
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(700))
                    session.prewarmOpenPanelIfNeeded()
                }
            }
    }
}

@main
struct LeporaApp: App {
    @NSApplicationDelegateAdaptor(LeporaAppDelegate.self) private var appDelegate
    @State private var session = DocumentSession()
    @State private var settings = AppSettings.shared

    var body: some Scene {
        Window("Lepora", id: "main") {
            MainWindowHost(
                session: session,
                settings: settings,
                appDelegate: appDelegate,
                onConfigureWindowAppearance: configureWindowAppearance
            )
        }
        .handlesExternalEvents(matching: ["*"])
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1240, height: 800)
        .commands {
            // File menu
            CommandGroup(replacing: .newItem) {
                Button("新建文档") {
                    session.createNewDocument()
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("打开文件或文件夹…") {
                    session.openFilePanel()
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("打开工作区文件夹…") {
                    session.openFolderPanel()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])

                Menu("最近打开") {
                    if session.recentFiles.isEmpty {
                        Text("暂无最近打开的文档")
                    } else {
                        ForEach(session.recentFiles, id: \.path) { url in
                            Button(url.deletingPathExtension().lastPathComponent) {
                                session.openFile(url)
                            }
                        }
                        Divider()
                        Button("清空最近打开") {
                            session.clearRecentFiles()
                        }
                    }
                }

                Divider()

                Button("保存") {
                    session.saveDocument()
                }
                .keyboardShortcut("s", modifiers: .command)

                Button("另存为…") {
                    session.saveDocumentAs()
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])

                Button("关闭标签页") {
                    session.closeActiveTab()
                }
                .keyboardShortcut("w", modifiers: .command)

                Divider()

                Button("上一个标签页") {
                    session.selectPreviousTab()
                }
                .keyboardShortcut("[", modifiers: [.command, .shift])

                Button("下一个标签页") {
                    session.selectNextTab()
                }
                .keyboardShortcut("]", modifiers: [.command, .shift])

                Divider()

                Button("导出为 PDF…") {
                    session.exportPDF()
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])

                Button("导出为独立 HTML…") {
                    session.exportHTML()
                }
                .keyboardShortcut("e", modifiers: [.command, .shift, .option])

                Divider()

                Button("打开功能示例指南") {
                    session.openWelcomeShowcase()
                }
            }

            // Find & Quick Open in Edit menu
            CommandGroup(after: .textEditing) {
                Divider()
                Button("查找与替换") {
                    session.openFindBar()
                }
                .keyboardShortcut("f", modifiers: .command)

                Button("快速跳转与命令面板") {
                    withAnimation(.snappy(duration: 0.18)) {
                        session.isQuickOpenVisible.toggle()
                    }
                }
                .keyboardShortcut("p", modifiers: .command)

                Button("命令面板") {
                    withAnimation(.snappy(duration: 0.18)) {
                        session.isQuickOpenVisible.toggle()
                    }
                }
                .keyboardShortcut("k", modifiers: .command)
            }

            // Format & Paragraph menu (Typora shortcuts)
            CommandMenu("格式") {
                Button("一级标题") { session.execCommand("h1") }
                    .keyboardShortcut("1", modifiers: .command)
                Button("二级标题") { session.execCommand("h2") }
                    .keyboardShortcut("2", modifiers: .command)
                Button("三级标题") { session.execCommand("h3") }
                    .keyboardShortcut("3", modifiers: .command)
                Button("四级标题") { session.execCommand("h4") }
                    .keyboardShortcut("4", modifiers: .command)
                Button("正文段落") { session.execCommand("paragraph") }
                    .keyboardShortcut("0", modifiers: .command)

                Divider()

                Button("加粗") { session.execCommand("bold") }
                    .keyboardShortcut("b", modifiers: .command)
                Button("斜体") { session.execCommand("italic") }
                    .keyboardShortcut("i", modifiers: .command)
                Button("下划线") { session.execCommand("underline") }
                    .keyboardShortcut("u", modifiers: .command)
                Button("删除线") { session.execCommand("strike") }
                    .keyboardShortcut("x", modifiers: [.control, .shift])
                Button("高亮标记") { session.execCommand("highlight") }
                Button("行内代码") { session.execCommand("inlineCode") }
                    .keyboardShortcut("`", modifiers: .control)

                Divider()

                Button("插入图片…") { session.insertImagePanel() }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                Button("插入行内公式 ($…$)") { session.execCommand("inlineMath") }
                Button("插入块级公式 ($$…$$)") { session.execCommand("displayMath") }
                    .keyboardShortcut("b", modifiers: [.command, .option])
                Button("插入 Mermaid 图表") { session.execCommand("mermaid") }
                    .keyboardShortcut("m", modifiers: [.command, .option])
                Button("插入表格") { session.execCommand("table") }
                    .keyboardShortcut("t", modifiers: [.command, .option])
                Button("插入代码块") { session.execCommand("codeBlock", arg: "swift") }
                    .keyboardShortcut("c", modifiers: [.command, .option])
                Button("引用块") { session.execCommand("blockquote") }
                    .keyboardShortcut("q", modifiers: [.command, .option])
                Button("任务清单") { session.execCommand("taskList") }
                Button("分割线") { session.execCommand("hr") }
            }

            // View menu
            CommandMenu("视图") {
                Button(session.isSidebarVisible ? "收起左侧边栏" : "展开左侧边栏") {
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                        session.isSidebarVisible.toggle()
                    }
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])

                Button(session.isOutlineVisible ? "收起右侧大纲" : "展开右侧大纲") {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                        session.isOutlineVisible.toggle()
                    }
                }
                .keyboardShortcut("o", modifiers: [.command, .option])

                Button(session.editorMode == .wysiwyg ? "切换到源码模式" : "切换到阅读模式") {
                    withAnimation(.snappy(duration: 0.2)) {
                        session.toggleEditorMode()
                    }
                }
                .keyboardShortcut("/", modifiers: .command)

                Divider()

                Menu("外观主题") {
                    ForEach(EditorTheme.allCases) { theme in
                        Button {
                            settings.theme = theme
                            Self.syncAppearance(for: theme)
                            session.applySettings(settings)
                            Self.syncDockIcon(for: theme)
                        } label: {
                            HStack {
                                Text(theme.displayName)
                                if settings.theme == theme {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }

                Divider()

                Toggle("专注模式", isOn: $settings.focusMode)
                    .keyboardShortcut("f", modifiers: [.command, .shift])

                Toggle("打字机模式", isOn: $settings.typewriterMode)
                    .keyboardShortcut("t", modifiers: [.command, .shift])

                Divider()

                Button("增大字号") {
                    settings.fontSize = min(24, settings.fontSize + 1)
                }
                .keyboardShortcut("+", modifiers: .command)

                Button("减小字号") {
                    settings.fontSize = max(12, settings.fontSize - 1)
                }
                .keyboardShortcut("-", modifiers: .command)
            }
        }

        Settings {
            SettingsView(settings: settings)
        }
    }

    /// Synchronizes AppKit window/app appearance directly instead of relying on SwiftUI's
    /// `.preferredColorScheme(nil)`, which fails to reset `NSWindow.appearance` back to system on macOS.
    static func syncAppearance(for theme: EditorTheme) {
        let target: NSAppearance? = {
            switch theme {
            case .system, .translucent:
                return nil
            case .light, .paper:
                return NSAppearance(named: .aqua)
            case .dark:
                return NSAppearance(named: .darkAqua)
            }
        }()
        NSApplication.shared.appearance = target
        for window in NSApplication.shared.windows {
            window.appearance = nil
        }
    }

    static func syncDockIcon(for theme: EditorTheme) {
        switch theme {
        case .system, .translucent:
            // Let macOS 26/27 natively render our Liquid Glass Assets.car icon (auto Light / Dark / Clear)
            NSApplication.shared.applicationIconImage = nil
        case .light, .paper:
            if let url = Bundle.main.url(forResource: "DockIconLight", withExtension: "png"),
               let img = NSImage(contentsOf: url) {
                NSApplication.shared.applicationIconImage = img
            }
        case .dark:
            if let url = Bundle.main.url(forResource: "DockIconDark", withExtension: "png"),
               let img = NSImage(contentsOf: url) {
                NSApplication.shared.applicationIconImage = img
            }
        }
    }

    private func configureWindowAppearance() {
        DispatchQueue.main.async {
            for window in NSApplication.shared.windows where !(window is NSPanel) {
                if window.toolbar == nil {
                    window.toolbar = NSToolbar(identifier: "LeporaUnifiedToolbar")
                }
                window.toolbarStyle = .unified
                window.titlebarSeparatorStyle = .none
                window.titleVisibility = .hidden
                window.titlebarAppearsTransparent = true
                window.isMovableByWindowBackground = false
                window.backgroundColor = .clear
                window.isOpaque = false
            }
        }
    }
}
