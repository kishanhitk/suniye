import Foundation

/// The last dictations of the app and the keyboard, for the keyboard's panel.
final class RecentDictations {
    private static let count = 30
    /// After the transcripts changed, or the first read ended.
    var onChange: (() -> Void)?
    private(set) var transcripts: [Transcript] = []
    /// False until the first read ends.
    private(set) var isLoaded = false
    private let files: TranscriptFiles
    /// Counts the deletes, so that a read that a delete overtook is read again.
    private var deletes = 0

    init(store: TranscriptStore) {
        files = TranscriptFiles(store: store)
    }

    func reload() async {
        while true {
            let mark = deletes
            let read = await files.newest(Self.count)
            if mark == deletes {
                transcripts = read
                isLoaded = true
                onChange?()
                return
            }
        }
    }

    /// Deletes the transcript for the app too.
    func delete(_ id: Transcript.ID) {
        deletes += 1
        transcripts.removeAll { $0.id == id }
        onChange?()
        files.change("deleted") {
            try $0.remove(id)
            RemoteDictation.clearWaiting(id)
            DarwinSignal.transcriptsChanged.post()
        }
    }
}
