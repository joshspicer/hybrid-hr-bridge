import Foundation
import HealthKit
import FossilKit

/// Saves watch activity to Apple Health: per-minute steps and heart rate, and workouts.
///
/// Every sample carries a sync identifier (HKMetadataKeySyncIdentifier), so saving the same minute
/// twice replaces it instead of double-counting — re-exporting stored history is safe.
/// Calories and SpO2 aren't exported: their units/support on Hybrid HR aren't confirmed by Gadgetbridge.
@MainActor
final class HealthSync {
    private let store = HKHealthStore()
    private static let steps = HKQuantityType(.stepCount)
    private static let heartRate = HKQuantityType(.heartRate)
    private static let bpm = HKUnit.count().unitDivided(by: .minute())

    static var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    /// Asks for write access. Returns false if Health isn't available or the request failed;
    /// HealthKit doesn't reveal whether the user allowed writing, so saves may still be rejected.
    func requestAuthorization() async -> Bool {
        guard Self.isAvailable else { return false }
        do {
            try await store.requestAuthorization(toShare: [Self.steps, Self.heartRate, HKObjectType.workoutType()], read: [])
            log.info("Health", "authorization requested (write: steps, heart rate, workouts)")
            return true
        } catch {
            log.error("Health", "authorization failed: \(error.localizedDescription)")
            return false
        }
    }

    var canWriteSteps: Bool { store.authorizationStatus(for: Self.steps) == .sharingAuthorized }

    /// Saves samples and workouts; returns how many objects were written.
    @discardableResult
    func save(samples: [ActivitySample], workouts: [WorkoutSummary], identity: WatchIdentity?) async -> Int {
        guard Self.isAvailable, !samples.isEmpty || !workouts.isEmpty else { return 0 }
        let device = HKDevice(name: identity?.modelName ?? "Hybrid HR", manufacturer: "Fossil", model: identity?.modelNumber,
                              hardwareVersion: nil, firmwareVersion: identity?.firmware.raw, softwareVersion: nil,
                              localIdentifier: nil, udiDeviceIdentifier: nil)
        var objects: [HKObject] = []
        for s in samples where s.wearingState != .notWearing {
            let start = s.date
            let end = start.addingTimeInterval(60)
            if s.stepCount > 0 {
                objects.append(HKQuantitySample(type: Self.steps, quantity: HKQuantity(unit: .count(), doubleValue: Double(s.stepCount)),
                                                start: start, end: end, device: device, metadata: Self.meta("steps", s.timestamp)))
            }
            if s.hasHeartRate {
                objects.append(HKQuantitySample(type: Self.heartRate, quantity: HKQuantity(unit: Self.bpm, doubleValue: Double(s.heartRate)),
                                                start: start, end: start, device: device, metadata: Self.meta("hr", s.timestamp)))
            }
        }
        var saved = 0
        do {
            // Batches keep a big backfill from failing as one huge transaction.
            for batch in stride(from: 0, to: objects.count, by: 500).map({ Array(objects[$0..<min($0 + 500, objects.count)]) }) {
                try await store.save(batch)
                saved += batch.count
            }
        } catch {
            log.error("Health", "saving \(objects.count) samples failed after \(saved): \(error.localizedDescription)")
        }
        for w in workouts { if await save(w, device: device) { saved += 1 } }
        log.info("Health", "saved \(saved) item(s): \(samples.count) minutes, \(workouts.count) workout(s)")
        return saved
    }

    private func save(_ w: WorkoutSummary, device: HKDevice) async -> Bool {
        let config = HKWorkoutConfiguration()
        config.activityType = Self.activityType(w.kind)
        let builder = HKWorkoutBuilder(healthStore: store, configuration: config, device: device)
        do {
            try await builder.beginCollection(at: w.start)
            try await builder.addMetadata(Self.meta("workout", Int(w.start.timeIntervalSince1970)))
            try await builder.endCollection(at: w.end)
            _ = try await builder.finishWorkout()
            return true
        } catch {
            log.error("Health", "saving \(w.kind) workout failed: \(error.localizedDescription)")
            return false
        }
    }

    private static func meta(_ kind: String, _ timestamp: Int) -> [String: Any] {
        [HKMetadataKeySyncIdentifier: "hybridhr-\(kind)-\(timestamp)", HKMetadataKeySyncVersion: 1]
    }

    /// Workout kinds from ActivityFileParser (Gadgetbridge) mapped to the closest HealthKit type.
    static func activityType(_ kind: WorkoutSummary.Kind) -> HKWorkoutActivityType {
        switch kind {
        case .running, .treadmill: .running
        case .cycling, .spinning: .cycling
        case .crossTrainer: .elliptical
        case .weightlifting: .traditionalStrengthTraining
        case .training: .functionalStrengthTraining
        case .walking: .walking
        case .rowingMachine: .rowing
        case .hiking: .hiking
        case .activity: .other
        }
    }
}
