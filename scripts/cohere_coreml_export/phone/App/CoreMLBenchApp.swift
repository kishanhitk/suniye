import SwiftUI
import UIKit

/// Launch arguments: `<tag>` runs the bench in the app process. `<tag> keyboard` writes
/// `keyboard-tag` and then shows a focused text field, so the keyboard that opens runs the
/// bench in its own process. Results go to the app group folder.
@main
struct CoreMLBenchApp: App {
    @State private var status = "Running"
    @State private var showsField = false
    private let arguments = Array(ProcessInfo.processInfo.arguments.dropFirst())

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 16) {
                Text(status)
                if showsField {
                    BenchField()
                        .frame(height: 120)
                        .border(.separator)
                }
            }
            .padding()
            .task {
                UIApplication.shared.isIdleTimerDisabled = true
                status = await start()
            }
        }
    }

    private func start() async -> String {
        guard let root = sharedFolder() else { return "failed: no app group folder" }
        guard FileManager.default.fileExists(atPath: root.appending(path: "model").path) else {
            return "No model in the app group folder"
        }
        let tag = arguments.first ?? "run"
        if arguments.dropFirst().first == "keyboard" {
            do {
                try tag.write(to: root.appending(path: "keyboard-tag"), atomically: true, encoding: .utf8)
            } catch {
                return "failed: \(error)"
            }
            showsField = true
            return "Keyboard run \(tag)"
        }
        return await Task.detached(priority: .userInitiated) {
            runBenchAndWrite(root: root, tag: tag, process: "app")
        }.value
    }
}

/// A text view that takes focus when it appears.
struct BenchField: UIViewRepresentable {
    final class Field: UITextView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                DispatchQueue.main.async { self.becomeFirstResponder() }
            }
        }
    }

    func makeUIView(context: Context) -> Field {
        let field = Field()
        field.font = .systemFont(ofSize: 18)
        return field
    }

    func updateUIView(_ field: Field, context: Context) {}
}
