import Foundation
import Observation
import SaumCore

@MainActor
@Observable
final class TrustedAppleDeviceMonitor {
    private(set) var devices: [TrustedAppleDeviceTelemetry] = []
    private(set) var isRefreshing = false
    private(set) var expandedDeviceIDs: Set<String> = []
    @ObservationIgnored private var generation = 0

    func clear() {
        generation &+= 1
        applySnapshot([])
    }

    func applySnapshot(_ snapshot: [TrustedAppleDeviceTelemetry]) {
        var seen = Set<String>()
        let unique = snapshot.filter { seen.insert($0.id).inserted }
        guard devices != unique else { return }
        devices = unique
        expandedDeviceIDs.formIntersection(seen)
    }

    func monitorWhileVisible() async {
        let started = generation
        while !Task.isCancelled && started == generation {
            await refresh()
            do {
                try await Task.sleep(for: .seconds(15))
            } catch {
                return
            }
        }
    }

    func setExpanded(_ deviceID: String, expanded: Bool) {
        if expanded {
            expandedDeviceIDs.insert(deviceID)
        } else {
            expandedDeviceIDs.remove(deviceID)
        }
    }

    private func refresh() async {
        guard !isRefreshing, let executable = Bundle.main.executableURL?.path else { return }
        let started = generation
        isRefreshing = true
        defer { isRefreshing = false }

        let connected = await Task.detached(priority: .utility) { TrustedAppleDeviceProbe.hasMobileDevice() }.value
        guard !Task.isCancelled, started == generation else { return }
        guard connected else {
            applySnapshot([])
            return
        }
        let result = await CommandRunner.run(
            executable: executable,
            arguments: ["--saum-trusted-apple-device-probe"],
            timeout: 6,
            captureStderr: false,
            maxOutputBytes: 32 * 1024,
            qos: .utility
        )
        guard !Task.isCancelled, started == generation else { return }
        guard result.exitCode == 0,
              let data = result.stdout.data(using: .utf8),
              let devices = try? JSONDecoder().decode([TrustedAppleDeviceTelemetry].self, from: data) else {
            applySnapshot([])
            return
        }
        applySnapshot(devices)
    }
}
