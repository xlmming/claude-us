import Foundation
import Darwin

@main struct UpgradeFixture {
    static func main() throws {
        let fm=FileManager.default
        let home=try canonical(fm.homeDirectoryForCurrentUser.path)
        guard home.hasPrefix("/private/tmp/claudeus-release."), home.hasSuffix("/upgrade-home"),
              try canonical(Bundle.main.bundleURL.path).hasPrefix(home+"/") else { exit(70) }
        let version=CommandLine.arguments[1]
        let nextVersion=CommandLine.arguments[2]
        let native=versions.appendingPathComponent(version)
        let nextNative=versions.appendingPathComponent(nextVersion)
        let previous=URL(fileURLWithPath:home+"/old-entry")
        try Install.verifyHelper(previous)
        try CodeProfile.prepare()
        let profileID=try CodeProfile.identity()
        let marker=CodeProfile.url.appendingPathComponent("upgrade-fixture")
        try Data("untouched".utf8).write(to:marker)
        let policy=Policy(expectedIPv4:"192.0.2.22", approvedBuild:"test")
        try policy.save()
        let project=URL(fileURLWithPath:home+"/demo")
        try fm.createDirectory(at:project,withIntermediateDirectories:true)
        let files=FilePolicy(mode:.strict,folders:[try FolderGrant(project)])
        try files.save(replacing:FilePolicy())
        try fm.createDirectory(at:commandFolder,withIntermediateDirectories:true)
        try fm.createSymbolicLink(at:cliEntry,withDestinationURL:native)
        try Install.bind(version)
        let saved=try Data(contentsOf:originalMetaFile)
        try fm.removeItem(at:cliEntry)
        try fm.copyItem(at:previous,to:cliEntry)
        let monitor=CodeMonitor()
        guard Install.configured(), !Install.currentGateInstalled(),
              monitor.read(force:true).warning?.contains("入口与本版") == true else {exit(71)}
        try Install.bind(version)
        let ready=monitor.read(force:true)
        guard Install.currentGateInstalled(), ready.warning == nil,
              ready.selected==version, ready.access==files, try Policy.read()==policy,
              try CodeProfile.identity()==profileID, try Data(contentsOf:marker)==Data("untouched".utf8),
              try Data(contentsOf:originalMetaFile)==saved else {exit(72)}
        print("PASS upgrade from prior gate: new helper selected, existing settings, grants, profile and backup retained")
        _ = try Install.restore()
        guard try fm.destinationOfSymbolicLink(atPath:cliEntry.path)==native.path,
              try FilePolicy.load()==files, try Policy.read()==policy,
              try Data(contentsOf:marker)==Data("untouched".utf8) else {exit(73)}
        print("PASS original symbolic link restored, settings and data retained")

        // Simulate official CLI updater replacing ~/.local/bin/claude with symlink to a new signed version in versions/.
        try Install.bind(version)
        try fm.removeItem(at:cliEntry)
        try fm.createSymbolicLink(at:cliEntry,withDestinationURL:nextNative)
        try Install.bind(nextVersion)
        let updatedMeta = try JSONDecoder().decode(OriginalCLIBackup.self, from: try Data(contentsOf:originalMetaFile))
        guard Install.currentGateInstalled(), try selectedVersion()==nextVersion,
              updatedMeta.kind == .symlink, updatedMeta.linkTarget == nextNative.path else { exit(74) }
        _ = try Install.restore()
        guard try fm.destinationOfSymbolicLink(atPath:cliEntry.path)==nextNative.path else { exit(75) }
        print("PASS official CLI symlink update to new signed version re-bound, metadata updated and restored")

        // Negative: symlink outside versions/ or unsigned binary in versions/ must still be rejected.
        try fm.removeItem(at:cliEntry)
        try fm.createSymbolicLink(at:cliEntry,withDestinationURL:native)
        try Install.bind(version)
        let savedAgain = try Data(contentsOf:originalMetaFile)
        try fm.removeItem(at:cliEntry)
        try fm.createSymbolicLink(atPath:cliEntry.path,withDestinationPath:"/usr/bin/true")
        do {
            try Install.bind(version)
            exit(76)
        } catch is Issue {}
        guard try Data(contentsOf:originalMetaFile)==savedAgain else { exit(77) }

        let unsignedBin = versions.appendingPathComponent("9.9.9")
        try fm.copyItem(at:URL(fileURLWithPath:"/usr/bin/true"), to:unsignedBin)
        try fm.removeItem(at:cliEntry)
        try fm.createSymbolicLink(at:cliEntry,withDestinationURL:unsignedBin)
        do {
            try Install.bind(version)
            exit(78)
        } catch is Issue {}
        guard try Data(contentsOf:originalMetaFile)==savedAgain else { exit(79) }
        try fm.removeItem(at:unsignedBin)
        print("PASS symlink outside versions/ and unsigned target in versions/ rejected on rebind")
    }
}
