//
//  ContentView+RemoteSessions.swift
//  Psyche - home screen (session list, navigation, settings entry)
//
//  ContentView, remote device sessions: loads sessions synced from other
//  devices for HomeBotListView. Its logger is stored in ContentView.swift.
//
//  Map of the ContentView files: ContentView/ContentView.swift.
//

import SwiftUI

extension ContentView {
    // MARK: - Remote Device Sessions

    // [T-ios-state-publish-offmain-crash] @MainActor: writes `remoteDeviceSessions`
    // (@State) after several ChatStore (actor) awaits; without this the
    // continuation could resume off-main and publish state from a background
    // thread (the [ChatSession] AttributeGraph-compare crash path).
    @MainActor
    func refreshRemoteDeviceSessions() async {
        let allDevices = await ChatStore.shared.listSyncDevices()
        let devices = allDevices.filter { $0.id != DeviceIdentity.deviceId }
        syncLog.info("[RemoteSync] refreshRemoteDeviceSessions: \(allDevices.count) total devices, \(devices.count) remote (self=\(DeviceIdentity.deviceId))")
        var result: [(device: SyncDevice, sessions: [ChatSession])] = []
        for device in devices {
            let remoteSessions = await ChatStore.shared.listRemoteSessions(deviceId: device.id)
            syncLog.info("[RemoteSync] device \(device.id) (\(device.deviceName)): \(remoteSessions.count) sessions")
            if !remoteSessions.isEmpty {
                result.append((device: device, sessions: remoteSessions))
            }
        }
        syncLog.info("[RemoteSync] Final result: \(result.count) devices with sessions")
        remoteDeviceSessions = result
    }
}
