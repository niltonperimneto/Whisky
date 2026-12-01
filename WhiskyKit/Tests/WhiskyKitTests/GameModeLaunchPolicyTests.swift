//
//  GameModeLaunchPolicyTests.swift
//  WhiskyKitTests
//
//  This file is part of Whisky.
//
//  Whisky is free software: you can redistribute it and/or modify it under the terms
//  of the GNU General Public License as published by the Free Software Foundation,
//  either version 3 of the License, or (at your option) any later version.
//
//  Whisky is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY;
//  without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
//  See the GNU General Public License for more details.
//
//  You should have received a copy of the GNU General Public License along with Whisky.
//  If not, see https://www.gnu.org/licenses/.
//

import Foundation
import Testing
@testable import WhiskyKit

struct GameModeLaunchPolicyTests {
    @Test func oldSettingsDefaultToOff() throws {
        let decoder = JSONDecoder()
        let settings = try decoder.decode(ProgramSettings.self, from: Data("{}".utf8))
        #expect(!settings.requestsGameMode)

        let id = GameRecordID.steam(appID: 271_590)
        let data = try JSONEncoder().encode(["id": id])
        let record = try decoder.decode(GameRecord.self, from: data)
        #expect(record.gameModeExecutable == nil)
    }

    @Test func steamReadinessChecksEnvironmentAndNotArguments() {
        let policy = "WHISKY_CHILD_LAUNCH_POLICY_PATH=/bottles/Steam Games/WhiskyGameModePolicy.json"
        let prefix = "WINEPREFIX=/bottles/Steam Games"
        func processData(argumentsAndEnvironment: String) -> ArraySlice<UInt8> {
            var argc: Int32 = 1
            let header = withUnsafeBytes(of: &argc) { Array($0) }
            return (header + Array(("/bin/wine\0\0" + argumentsAndEnvironment).utf8))[...]
        }

        #expect(GameModeLaunchPolicy.containsEnvironment(
            processData(argumentsAndEnvironment: "steam.exe\0\(prefix)\0\(policy)\0"),
            entries: [prefix, policy]
        ))
        #expect(!GameModeLaunchPolicy.containsEnvironment(
            processData(argumentsAndEnvironment: "\(policy)\0\(prefix)\0"),
            entries: [prefix, policy]
        ))
    }

    @Test func enumeratesExactSteamExecutablesWithoutEscapingTheInstall() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let install = root.appending(path: "drive_c/Steam/Grand Theft Auto V")
        let target = install.appending(path: "bin/GTA5.exe")
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data().write(to: target)
        let outside = root.appending(path: "outside.exe")
        try Data().write(to: outside)
        try FileManager.default.createSymbolicLink(
            at: install.appending(path: "escaped.exe"),
            withDestinationURL: outside
        )

        #expect(GameModeLaunchPolicy.steamExecutables(in: install).map(\.path) == ["bin/GTA5.exe"])
        #expect(GameModeLaunchPolicy.executablePaths(target, in: root)
            .contains("c:/Steam/Grand Theft Auto V/bin/GTA5.exe"))
    }

    /// A bottle with Steam and two installed games: SADX (GameDB profile) and
    /// a game the GameDB does not know.
    private func makeSteamBottle() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let steamRoot = root.appending(path: "drive_c/Program Files (x86)/Steam")
        let steamApps = steamRoot.appending(path: "steamapps")
        try FileManager.default.createDirectory(at: steamApps, withIntermediateDirectories: true)
        try Data().write(to: steamRoot.appending(path: "steam.exe"))
        for (appID, name, folder, exe) in [
            (71250, "Sonic Adventure DX", "Sonic Adventure DX", "sonic.exe"),
            (999_999, "Unprofiled Game", "Unprofiled Game", "game1.exe")
        ] {
            let install = steamApps.appending(path: "common").appending(path: folder)
            try FileManager.default.createDirectory(at: install, withIntermediateDirectories: true)
            try Data().write(to: install.appending(path: exe))
            try Data("""
            "AppState"
            {
                "appid"        "\(appID)"
                "name"        "\(name)"
                "installdir"        "\(folder)"
                "StateFlags"        "4"
            }
            """.utf8).write(to: steamApps.appending(path: "appmanifest_\(appID).acf"))
        }
        return root
    }

    @Test func steamSessionCarriesTheGameProfileToSteamLaunchedProcesses() throws {
        let bottle = try makeSteamBottle()
        defer { try? FileManager.default.removeItem(at: bottle) }
        let install = bottle.appending(path: "drive_c/Program Files (x86)/Steam/steamapps/common/Sonic Adventure DX")

        let session = GameModeLaunchPolicy.steamSessionSettings(appID: 71250, installURL: install, bottleURL: bottle)

        #expect(session.environment == ["WINE_SMC_HOOK_FIX": "1"])
        #expect(session.dllOverrides == "d3d8=b")
    }

    @MainActor
    @Test func policyFileListsProfiledGamesWithoutForcingGameMode() throws {
        let bottle = try makeSteamBottle()
        defer { try? FileManager.default.removeItem(at: bottle) }

        try GameModeLaunchPolicy.writeSteamPolicies(in: bottle, runtime: nil)

        let data = try Data(contentsOf: bottle.appending(path: "WhiskyGameModePolicy.json"))
        let file = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let policies = try #require(file["policies"] as? [[String: Any]])
        #expect(file["schemaVersion"] as? Int == 1)
        #expect(policies.count == 1)
        let sadx = try #require(policies.first)
        #expect(sadx["id"] as? String == "steam-71250")
        #expect(sadx["steamAppID"] as? Int == 71250)
        #expect(sadx["dllOverrides"] as? String == "d3d8=b")
        #expect((sadx["environment"] as? [String: String])?["WINE_SMC_HOOK_FIX"] == "1")
        // Game Mode was not chosen for this game, so the runtime must inherit it.
        #expect(sadx["gameMode"] == nil)
    }
}
