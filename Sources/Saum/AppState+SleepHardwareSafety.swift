import Foundation
import SaumCore

private struct SleepHardwareSafetyRead: Sendable {
    let selective: SMCSelectiveSnapshot
    let battery: BatteryReadResult
}

extension AppState {
    /// Performs the minimum SMC and SmartBattery read required while foreground telemetry is paused.
    func refreshSleepHardwareSafetyOnce(generation: UInt64) async {
        guard telemetryRunMode == .hardwareSafetyOnly, !Task.isCancelled else { return }
        let batteryGeneration = batterySampling.generation
        let fanGeneration = fanRefreshGeneration
        let smc = self.smcClient
        let previousVitals = latestSampledVitals
        let previousBattery = latestSampledBattery
        let options: SMCSampleOptions = [
            .fans, .socTemp, .fanTargets, .batteryControl, .batteryTempAndPower
        ]
        let read = await Task.detached(priority: .utility) {
            let selective = smc.readSelectiveSnapshot(options: options)
            let mergedThermal = BatteryMonitor.mergeSelectiveThermalPower(
                sampled: selective.thermalPower,
                options: options,
                previousVitals: previousVitals,
                previousBattery: previousBattery
            )
            let battery = BatteryMonitor.readTelemetryResult(
                smcClient: smc,
                preloadedThermalPower: mergedThermal,
                preloadedControlState: selective.batteryControl
            )
            return SleepHardwareSafetyRead(selective: selective, battery: battery)
        }.value

        guard !Task.isCancelled,
              telemetryGeneration == generation,
              telemetryRunMode == .hardwareSafetyOnly,
              batterySampling.generation == batteryGeneration,
              fanRefreshGeneration == fanGeneration else { return }

        let now = Date()
        lastHardwareSMCSampleAt = now
        lastSystemPowerSampleAt = now
        lastBatteryPowerSampleAt = now
        lastBatteryControlSampleAt = now
        lastFansHardwareSampleAt = now
        lastFanTargetsSampleAt = now

        let batteryFreshlySampled = applySampledBattery(read.battery, forcePublish: false)
        if case .transientError = read.battery {
            await stopForcedDischargeForInvalidTelemetryIfNeeded()
            guard !Task.isCancelled,
                  telemetryGeneration == generation,
                  batterySampling.generation == batteryGeneration,
                  fanRefreshGeneration == fanGeneration else { return }
        } else {
            lastSmartBatterySampleAt = now
        }

        if let fans = read.selective.fans {
            applySampledFans(fans, forcePublish: false)
        }
        guard !Task.isCancelled,
              telemetryGeneration == generation,
              batterySampling.generation == batteryGeneration,
              fanRefreshGeneration == fanGeneration else { return }

        if batteryFreshlySampled {
            await enforceBatteryPolicyIfNeeded(telemetry: latestSampledBattery)
        }
        guard !Task.isCancelled,
              telemetryGeneration == generation,
              batterySampling.generation == batteryGeneration,
              fanRefreshGeneration == fanGeneration else { return }
        await enforceFanCurveIfNeeded(
            sampledTempC: read.selective.thermalPower.socPeakTempC,
            currentFans: latestSampledFans,
            at: now
        )
    }
}
