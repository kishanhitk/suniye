import Foundation
import os

/// A loaded ONNX model. `run` blocks the calling thread for the duration of
/// the inference; callers own the threading decision. ORT documents `Run` as
/// thread-safe, hence the unchecked conformance.
final class OrtSession: @unchecked Sendable {
    private let handle: OpaquePointer

    init(modelPath: String, intraOpThreads: Int) throws {
        let api = OnnxRuntime.api.pointee
        let environment = try OnnxRuntime.sharedEnvironment()

        var options: OpaquePointer?
        try OnnxRuntime.check(api.CreateSessionOptions(&options))
        defer {
            api.ReleaseSessionOptions(options)
        }
        try OnnxRuntime.check(api.SetIntraOpNumThreads(options, Int32(max(1, intraOpThreads))))
        try OnnxRuntime.check(api.SetSessionGraphOptimizationLevel(options, ORT_ENABLE_ALL))

        var session: OpaquePointer?
        try OnnxRuntime.check(api.CreateSession(environment, modelPath, options, &session))
        handle = session!
    }

    deinit {
        OnnxRuntime.api.pointee.ReleaseSession(handle)
    }

    /// The shape the model declares for the input `name`; -1 marks a dynamic dimension.
    func inputShape(named name: String) throws -> [Int64] {
        let api = OnnxRuntime.api.pointee
        let allocator = try OnnxRuntime.defaultAllocator()
        var count = 0
        try OnnxRuntime.check(api.SessionGetInputCount(handle, &count))
        for index in 0 ..< count {
            var rawName: UnsafeMutablePointer<CChar>?
            try OnnxRuntime.check(api.SessionGetInputName(handle, index, allocator, &rawName))
            let inputName = rawName.map { String(cString: $0) }
            try OnnxRuntime.check(api.AllocatorFree(allocator, rawName))
            guard inputName == name else {
                continue
            }
            var typeInfo: OpaquePointer?
            try OnnxRuntime.check(api.SessionGetInputTypeInfo(handle, index, &typeInfo))
            defer {
                api.ReleaseTypeInfo(typeInfo)
            }
            var tensorInfo: OpaquePointer?
            try OnnxRuntime.check(api.CastTypeInfoToTensorInfo(typeInfo, &tensorInfo))
            guard let tensorInfo else {
                throw OnnxRuntime.RuntimeError(message: "input \(name) is not a tensor")
            }
            return try OnnxRuntime.dimensions(of: tensorInfo)
        }
        throw OnnxRuntime.RuntimeError(message: "the model has no input \(name)")
    }

    func run(inputs: [(name: String, tensor: OrtTensor)], outputNames: [String], cancellation: OrtRunCancellation? = nil) throws -> [OrtTensor] {
        let inputNames = inputs.map { strdup($0.name) }
        let outputCNames = outputNames.map { strdup($0) }
        defer {
            inputNames.forEach { free($0) }
            outputCNames.forEach { free($0) }
        }

        let inputNamePointers = inputNames.map { UnsafePointer($0) }
        let outputNamePointers = outputCNames.map { UnsafePointer($0) }
        let inputValues: [OpaquePointer?] = inputs.map(\.tensor.handle)
        var outputValues = [OpaquePointer?](repeating: nil, count: outputNames.count)

        try OnnxRuntime.check(
            OnnxRuntime.api.pointee.Run(
                handle,
                cancellation?.handle,
                inputNamePointers,
                inputValues,
                inputs.count,
                outputNamePointers,
                outputNames.count,
                &outputValues
            )
        )
        return try outputValues.map { value in
            guard let value else {
                throw OnnxRuntime.RuntimeError(message: "Run returned a nil output without an error status")
            }
            return OrtTensor.adopt(value)
        }
    }
}

/// Ends the `run` calls that use it, from any thread: a running one exits at
/// its next operator, and a later one fails at once.
final class OrtRunCancellation: @unchecked Sendable {
    fileprivate let handle: OpaquePointer
    private let cancelled = OSAllocatedUnfairLock(initialState: false)

    init() throws {
        var options: OpaquePointer?
        try OnnxRuntime.check(OnnxRuntime.api.pointee.CreateRunOptions(&options))
        handle = options!
    }

    deinit {
        OnnxRuntime.api.pointee.ReleaseRunOptions(handle)
    }

    var isCancelled: Bool {
        cancelled.withLock { $0 }
    }

    func cancel() {
        cancelled.withLock { $0 = true }
        try? OnnxRuntime.check(OnnxRuntime.api.pointee.RunOptionsSetTerminate(handle))
    }
}
