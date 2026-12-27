// control <file>: the same fixed work every 60 s, as a measure of the machine that does not depend on the app.
// Each round writes a line: the epoch of its start, its wall seconds, its CPU seconds, and one bit of its result,
// which keeps the compiler from removing the work.
import Foundation

func now(_ clock: clockid_t) -> Double {
    var time = timespec()
    clock_gettime(clock, &time)
    return Double(time.tv_sec) + Double(time.tv_nsec) / 1e9
}

guard CommandLine.arguments.count == 2, FileManager.default.createFile(atPath: CommandLine.arguments[1], contents: nil),
      let file = FileHandle(forWritingAtPath: CommandLine.arguments[1]) else {
    FileHandle.standardError.write(Data("usage: control <file>\n".utf8))
    exit(2)
}
file.write(Data("epoch\twall_s\tcpu_s\tcheck\n".utf8))
while true {
    let start = Date().timeIntervalSince1970
    let wall = now(CLOCK_MONOTONIC), cpu = now(CLOCK_PROCESS_CPUTIME_ID)
    var hash: UInt64 = 14_695_981_039_346_656_037
    for step in 0 ..< UInt64(300_000_000) {
        hash = (hash ^ step) &* 1_099_511_628_211
    }
    let wallTime = now(CLOCK_MONOTONIC) - wall, cpuTime = now(CLOCK_PROCESS_CPUTIME_ID) - cpu
    file.write(Data(String(format: "%.0f\t%.3f\t%.3f\t%llu\n", start, wallTime, cpuTime, hash & 1).utf8))
    Thread.sleep(forTimeInterval: max(1, 60 - wallTime))
}
