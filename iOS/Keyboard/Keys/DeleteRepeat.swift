/// The repeats of a held delete key, on the keys and on the emoji panel: after half a
/// second one character every 0.1 s, and after 15 repeats one word every 0.25 s.
enum DeleteRepeat {
    static func start(_ delete: @escaping @MainActor (_ wholeWord: Bool) -> Void) -> Task<Void, Never> {
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            var repeats = 0
            while !Task.isCancelled {
                repeats += 1
                let wholeWord = repeats > 15
                delete(wholeWord)
                try? await Task.sleep(for: .milliseconds(wholeWord ? 250 : 100))
            }
        }
    }
}
