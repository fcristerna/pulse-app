#if DEBUG
    import Foundation

    /// Inject only with a UUID-scoped generated-data repository. Reads delegate unchanged.
    /// The first successful real commit loses its acknowledgement; unchanged retry uses its real receipt.
    actor DurableAvailabilityAckLossPort: ManualAvailabilityBridgePort {
        private let base: any ManualAvailabilityBridgePort
        let syntheticTestRunID: UUID
        private var lostAcknowledgement = false
        private struct SimulatedAcknowledgementLoss: Error, Sendable {}

        init(base: any ManualAvailabilityBridgePort, syntheticTestRunID: UUID) {
            self.base = base; self.syntheticTestRunID = syntheticTestRunID
        }
        func load(_ week: RollingTrainingWeek) async throws -> ManualAvailabilityWeek {
            try await base.load(week)
        }
        func apply(_ command: ManualAvailabilityCommand, recordedAt: String) async throws
            -> ManualAvailabilityReceipt
        {
            let receipt = try await base.apply(command, recordedAt: recordedAt)
            if !lostAcknowledgement {
                lostAcknowledgement = true
                throw SimulatedAcknowledgementLoss()
            }
            return receipt
        }
    }
#endif
