// Times the Core ML export as an app runs it: compiled .mlmodelc files, Core ML on the
// CPU and the Neural Engine, input arrays made once and the self-attention cache written
// in place. It decodes each clip greedily with the clean English prompt and stops at end
// of text or at loop rule v2's token limit. The log-mel frames come from
// `eval.py mels`, so the times leave out the front end.
//
//     swiftc -O bench/main.swift bench/BenchCore.swift -o coreml-bench
//     ./coreml-bench <export folder> <compiled folder> <mel folder> <f32 folder> <output.json>
//
// <compiled folder> keeps the .mlmodelc files between runs; the first run compiles them.
import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count == 5 else {
    FileHandle.standardError.write(Data("usage: coreml-bench <export folder> <compiled folder> <mel folder> <f32 folder> <output.json>\n".utf8))
    exit(2)
}
let (report, summary) = try runBench(
    folder: URL(fileURLWithPath: arguments[0]),
    compiledFolder: URL(fileURLWithPath: arguments[1]),
    melFolder: URL(fileURLWithPath: arguments[2]),
    sampleFolder: URL(fileURLWithPath: arguments[3])
)
try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: arguments[4]))
print(summary)
