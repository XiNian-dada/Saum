import Foundation
import Observation
import os
import SaumCore

@MainActor
@Observable
final class TrustedAppleDeviceMonitor {
    private(set) var devices: [TrustedAppleDeviceTelemetry] = []
    private(set) var isRefreshing = false
    private(set) var expandedDeviceIDs: Set<String> = []

    func monitorWhileVisible() async {
        while !Task.isCancelled {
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
        isRefreshing = true
        defer { isRefreshing = false }

        let result = await CommandRunner.run(
            executable: executable,
            arguments: ["--saum-trusted-apple-device-probe"],
            timeout: 6,
            captureStderr: false,
            maxOutputBytes: 32 * 1024,
            qos: .utility
        )
        guard !Task.isCancelled, result.exitCode == 0,
              let data = result.stdout.data(using: .utf8),
              let devices = try? JSONDecoder().decode([TrustedAppleDeviceTelemetry].self, from: data) else { return }
        self.devices = devices
        expandedDeviceIDs.formIntersection(Set(devices.map { $0.id }))
    }
}
