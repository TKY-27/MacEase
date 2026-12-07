import Engine
import Foundation
import Testing
import Vision

struct MissingCapabilityOnDevice: Error, CustomStringConvertible {
    let capability: Capability

    var description: String { "\(capability.rawValue) is missing, but MACEASE_DEVICE_TESTS=1 requires it" }
}

private enum TextRecognitionCapability {
    /// A hung recogniser costs one wait.
    static let unavailableReason = Task {
        try await TextRecognitionProbe.unavailableReason { image in
            var request = RecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.automaticallyDetectsLanguage = true
            let observations = try await request.perform(on: image)
            return observations.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        }
    }
}

extension Trait where Self == ConditionTrait {
    static var requiresTextRecognition: Self {
        .requires(.textRecognition) { try await TextRecognitionCapability.unavailableReason.value == nil }
    }

    /// `make test-device` fails instead of skipping.
    static func requires(_ capability: Capability, probe: @escaping @Sendable () async throws -> Bool) -> Self {
        .enabled("Requires \(capability.rawValue)") {
            let present = try await probe()
            if !present, ProcessInfo.processInfo.environment["MACEASE_DEVICE_TESTS"] == "1" {
                throw MissingCapabilityOnDevice(capability: capability)
            }
            return present
        }
    }
}
