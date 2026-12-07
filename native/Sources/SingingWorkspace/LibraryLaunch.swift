import AppKit
import SwiftUI
import MaterialLibrary

@MainActor
final class LibraryLaunch: NSObject, NSApplicationDelegate {
    var show: (() -> Void)?
    private var launching = true
    private weak var lastDocument: NSWindow?

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !flag, let show else { return true }
        show()
        return false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // AppKit can finish ordering the initial Window after Finder's open requests.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.finish()
        }
    }

    func documentAppeared(_ window: NSWindow) {
        guard launching else { return }
        lastDocument = window
    }

    private func finish() {
        launching = false
        guard let document = lastDocument, document.isVisible,
              NSApp.orderedWindows.first?.title == "教材ライブラリ" else { return }
        document.makeKeyAndOrderFront(nil)
    }
}

struct DocumentWindowProbe: NSViewRepresentable {
    let launch: LibraryLaunch
    let url: URL?
    final class Probe: NSView {
        weak var launch: LibraryLaunch?
        var original: Task<String?, Never>?
        var url: URL? {
            didSet {
                guard oldValue != url else { return }
                if let oldValue { LibraryController.shared.editorClosed(oldValue, original: original) }
                original = url.map { url in
                    Task.detached { try? LibraryScanner.identity(url) }
                }
                if window != nil { OpenProjects.shared.update(self, url) }
            }
        }
        override func viewDidMoveToWindow() {
            OpenProjects.shared.update(self, window == nil ? nil : url)
            if let window { launch?.documentAppeared(window) }
        }
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { OpenProjects.shared.update(self, nil) }
            super.viewWillMove(toWindow: newWindow)
        }
    }
    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.url = url
        view.launch = launch
        return view
    }
    func updateNSView(_ nsView: Probe, context: Context) { nsView.url = url }
    static func dismantleNSView(_ view: Probe, coordinator: ()) {
        view.url = nil
        OpenProjects.shared.update(view, nil)
    }
}

struct LibrarySceneContent: View {
    let launch: LibraryLaunch
    @Environment(\.openWindow) private var open
    var body: some View {
        MaterialLibraryView().onAppear { launch.show = { open(id: "materials") } }
    }
}
