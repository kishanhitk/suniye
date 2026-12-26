import Foundation

/// One Core ML Nano release on Suniye's model host. Each file is pinned by its size and SHA-256,
/// so a changed file on the host never reaches the keyboard.
nonisolated struct NanoRelease: Sendable {
    struct File: Sendable {
        /// The path in the release, also the path on the phone.
        let path: String
        let bytes: Int64
        let sha256: String
    }

    static let current = NanoRelease(
        id: "cohere-transcribe-2.0-nano-coreml-int8-5c711e69-r1",
        files: [
            File(path: "CohereNanoDecoder.mlpackage/Data/com.apple.CoreML/model.mlmodel", bytes: 182249, sha256: "22343ca39a346172e7ed27f3521537a89dbfa71261b548581a06e3619ce8ab45"),
            File(path: "CohereNanoDecoder.mlpackage/Data/com.apple.CoreML/weights/weight.bin", bytes: 75706880, sha256: "97126c193423bc1f93d431074de844ef863134e7f7f0a3d03ff24f95e30b6cfb"),
            File(path: "CohereNanoDecoder.mlpackage/Manifest.json", bytes: 617, sha256: "446fa51ad24e30bb70dc5770303b75fc4ca02f0df5540dadc40ef12f3906a179"),
            File(path: "CohereNanoEncoder.mlpackage/Data/com.apple.CoreML/model.mlmodel", bytes: 1065606, sha256: "b5795280538b62530b3d3d8ea8fb2a6175b0b7775870eddd698cadc7dbbc2e6f"),
            File(path: "CohereNanoEncoder.mlpackage/Data/com.apple.CoreML/weights/weight.bin", bytes: 368455552, sha256: "33a3ed1e6222491556c552be3270cda8fd124c95d749a7dfc4f7d821ecb35354"),
            File(path: "CohereNanoEncoder.mlpackage/Manifest.json", bytes: 617, sha256: "a8b1e8662fc31e820e83d2bdc5c4fb5684947291cc998ce6e173f482be536d6c"),
            File(path: "LICENSE-model.md", bytes: 1217, sha256: "7e66b5ff081c467e03f6548e69ca5f9fcb63057ce71dac7e8a834511ccd2ca41"),
            File(path: "dec_rope_cos_256x128_f16.bin", bytes: 65536, sha256: "cdf65e5353a23417445a93a56682646ace02be0314be727821c47ba94d1ad87d"),
            File(path: "dec_rope_sin_256x128_f16.bin", bytes: 65536, sha256: "a439a84cd5d27d1786eb920669e02f57e59eb6297770e7fb7ac300fcab44b385"),
            File(path: "embed_scales_16384_f16.bin", bytes: 32768, sha256: "f7a8478a6ae63f856bdfcede223c7dca93121b2271c7b56b555e24e769918930"),
            File(path: "embed_tokens_16384x1024_i8.bin", bytes: 16777216, sha256: "49c4dfce898a74b6dc26076ba6ca6e64745312c7a7e268d1319aab5a4565c4dc"),
            File(path: "mel_filters_128x257_f32.bin", bytes: 131584, sha256: "bce5ec5f194a5913f6508cee5a85512e7bad2352db8fc28f5c6ff75af8b09137"),
            File(path: "metadata.json", bytes: 3152, sha256: "a0a6fee39ba461e428794fde9001b4d57139b45c991e4ef33dc534816eb17a3a"),
            File(path: "tokenizer.json", bytes: 1816684, sha256: "e1d0e811976d86979b8d4320d26b52c626b45588b1d9bb39846613bdb054fee5"),
            File(path: "LICENSE", bytes: 11358, sha256: "cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30"),
            File(path: "NOTICE", bytes: 854, sha256: "b4129dd144d32960e4488c5fdde906b6834a6d58796edb4f706591b408dbd21d"),
        ]
    )

    let id: String
    let files: [File]

    var url: URL { URL(string: "https://models.suniye.app/\(id)/")! }

    var bytes: Int64 { files.reduce(0) { $0 + $1.bytes } }
}
