import Foundation

extension PlatformPreset {
    public init(workflowID: UUID, name: String, video: MediaLimits) {
        self.init(id: workflowID.uuidString, name: LocalizedName(en: name, ja: name), video: video)
    }
}
