# LocalVQE v1.4-AEC (echo cancellation)

Apache-2.0 (see LICENSE). The neural echo canceller Waffle runs on the mic, with the system audio as the reference.

- `LocalVQEAECResidualMask.mlmodelc`: the Core ML residual mask from [aufklarer/LocalVQE-v1.4-AEC-200K-CoreML](https://huggingface.co/aufklarer/LocalVQE-v1.4-AEC-200K-CoreML) at revision `10e904d53a1303bb46eb17950b1c840543d0af75`, exported from [LocalAI-io/LocalVQE](https://huggingface.co/LocalAI-io/LocalVQE) run v1.4.r005.
- `frontend.f32`: the 2,742 controller weights and the 512-sample analysis window from that repo's `LocalVQEAECFrontend.npz`, as raw little-endian Float32 in the order `LocalVQEAECWeights.swift` of speech-swift reads them (layout in `Sources/Waffle/Echo.swift`).
- `Sources/LocalVQEAECFrontend` (delay estimation and the adaptive filter, C++) and the Swift around the model in `Sources/Waffle/Echo.swift` come from [soniqo/speech-swift](https://github.com/soniqo/speech-swift) at commit `ef9f738aced65f069fb5752e8b48f1c5e03d0527`, itself derived from [localai-org/LocalVQE](https://github.com/localai-org/LocalVQE).
