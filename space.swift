// space <folder> [fill <file> <bytes to leave>]: the free space that macOS reports for the volume of a folder, or a file that takes the rest of it.
import Foundation

let url = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let arguments = CommandLine.arguments

if arguments.count == 5, arguments[2] == "fill" {
    let free = Int64(try url.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity ?? 0)
    let file = open(arguments[3], O_CREAT | O_WRONLY, 0o600)
    // APFS gives one allocation at most a part of the disk, so it takes several.
    var left = free - (Int64(arguments[4]) ?? 0), size: Int64 = 0
    while left > 0 {
        var store = fstore_t(fst_flags: UInt32(F_ALLOCATEALL), fst_posmode: F_PEOFPOSMODE, fst_offset: 0, fst_length: min(left, 4_000_000_000), fst_bytesalloc: 0)
        guard fcntl(file, F_PREALLOCATE, &store) != -1, store.fst_bytesalloc > 0 else {
            print("no more after \(size) bytes: \(String(cString: strerror(errno)))")
            break
        }
        left -= store.fst_bytesalloc
        size += store.fst_bytesalloc
        ftruncate(file, off_t(size))
    }
    close(file)
    exit(0)
}

let values = try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey, .volumeTotalCapacityKey])
func gb(_ bytes: Int64?) -> String { bytes.map { String(format: "%.2f GB", Double($0) / 1e9) } ?? "none" }
print("important \(gb(values.volumeAvailableCapacityForImportantUsage)), plain \(gb(values.volumeAvailableCapacity.map(Int64.init))), total \(gb(values.volumeTotalCapacity.map(Int64.init)))")
