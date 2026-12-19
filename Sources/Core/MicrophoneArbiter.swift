import Foundation

public enum MicrophoneOwner: Hashable, Sendable {
    case dictation, recording
}

public struct MicrophoneLease: Equatable, Sendable {
    public let id: UUID
    public let owner: MicrophoneOwner
    public let generation: UInt64
}

public enum MicrophoneConflictError: Error, Equatable {
    case alreadyInUse(MicrophoneOwner)
    case invalidGeneration
}

public enum MicrophoneReleaseReason: Sendable, Equatable {
    case suspension(SystemSuspensionReason)
    case permissionRevoked
    case moduleDisabled
    case configurationChanged
}

public actor MicrophoneArbiter {
    public private(set) var currentLease: MicrophoneLease?
    private var stop: (@Sendable (MicrophoneReleaseReason) -> Void)?
    private var minimumGeneration: [MicrophoneOwner: UInt64] = [:]

    public init() {}

    public func acquire(
        owner: MicrophoneOwner, generation: UInt64,
        onForceRelease: @escaping @Sendable (MicrophoneReleaseReason) -> Void
    ) -> Result<MicrophoneLease, MicrophoneConflictError> {
        if let currentLease { return .failure(.alreadyInUse(currentLease.owner)) }
        guard generation >= minimumGeneration[owner, default: 0] else { return .failure(.invalidGeneration) }
        let lease = MicrophoneLease(id: UUID(), owner: owner, generation: generation)
        currentLease = lease
        stop = onForceRelease
        return .success(lease)
    }

    public func release(_ lease: MicrophoneLease) {
        guard currentLease == lease else { return }
        currentLease = nil
        stop = nil
    }

    public func forceReleaseAll(reason: MicrophoneReleaseReason) {
        guard let lease = currentLease else { return }
        let callback = stop
        release(lease)
        callback?(reason)
    }

    func invalidate(before generation: UInt64, owners: Set<MicrophoneOwner>, reason: MicrophoneReleaseReason) {
        for owner in owners { minimumGeneration[owner] = max(minimumGeneration[owner, default: 0], generation) }
        if let currentLease, currentLease.generation < generation, owners.contains(currentLease.owner) {
            forceReleaseAll(reason: reason)
        }
    }
}
