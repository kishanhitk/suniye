import os
import UIKit

/// Runs the bench once in the keyboard process when the app has left a `keyboard-tag`
/// file in the app group folder. The file is removed first, so the next appearance
/// of the keyboard does not run again.
final class KeyboardViewController: UIInputViewController {
    private let label = UILabel()
    private var tracer: DispatchSourceTimer?

    override func viewDidLoad() {
        super.viewDidLoad()
        label.numberOfLines = 0
        label.font = .systemFont(ofSize: 13)
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            label.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
            view.heightAnchor.constraint(equalToConstant: 220),
        ])
        label.text = "Bench keyboard"
    }

    /// Appends "seconds footprintMiB availableMiB" every half second, so a run that the
    /// system stops still shows how far it got.
    private func trace(into file: URL) {
        FileManager.default.createFile(atPath: file.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: file) else { return }
        let start = DispatchTime.now()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "trace"))
        timer.schedule(deadline: .now(), repeating: .milliseconds(500))
        timer.setEventHandler {
            let line = String(format: "%.1f %.1f %.1f\n", milliseconds(since: start) / 1000,
                              Double(footprint().now) / 1_048_576, Double(os_proc_available_memory()) / 1_048_576)
            handle.write(Data(line.utf8))
            try? handle.synchronize()
        }
        timer.resume()
        tracer = timer
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard let root = sharedFolder() else {
            label.text = "No app group folder. Allow Full Access."
            return
        }
        let tagFile = root.appending(path: "keyboard-tag")
        let tag: String
        do {
            tag = try String(contentsOf: tagFile, encoding: .utf8)
        } catch {
            label.text = "No run. Full Access: \(hasFullAccess). \(error.localizedDescription)"
            return
        }
        try? FileManager.default.removeItem(at: tagFile)
        label.text = "Running \(tag)"
        trace(into: root.appending(path: "\(tag).trace.txt"))
        Task {
            label.text = await Task.detached(priority: .userInitiated) {
                runBenchAndWrite(root: root, tag: tag, process: "keyboard")
            }.value
            tracer?.cancel()
            tracer = nil
        }
    }
}
