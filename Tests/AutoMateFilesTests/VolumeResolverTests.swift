import Foundation
import Testing
@testable import AutoMateFiles

private struct FakeVolumes: VolumeListing {
    var volumes: [MountedVolume]
    func mountedVolumes() -> [MountedVolume] { volumes }
}

private func vol(_ name: String, uuid: String? = nil, at mountPoint: String? = nil) -> MountedVolume {
    MountedVolume(name: name, mountPoint: mountPoint ?? "/Volumes/\(name)", uuid: uuid)
}

@Suite struct VolumeResolverTests {
    private func resolver(_ volumes: [MountedVolume], known: [String: String] = [:]) -> VolumeResolver {
        VolumeResolver(listing: FakeVolumes(volumes: volumes), knownIdentities: known)
    }

    @Test func pathsOutsideVolumesAreNotOnAVolume() {
        let r = resolver([])
        #expect(r.resolve("/Users/ja/Downloads") == .notOnVolume("/Users/ja/Downloads"))
        #expect(r.resolve("/Volumesnope/x") == .notOnVolume("/Volumesnope/x"))        // przedrostek nazwy to nie /Volumes/
        #expect(r.resolve("/Volumes") == .notOnVolume("/Volumes"))                      // sam katalog, bez dysku
    }

    @Test func aMountedVolumeIsAvailableAsIs() {
        let r = resolver([vol("Backup", uuid: "U1")])
        #expect(r.resolve("/Volumes/Backup/in") == .available("/Volumes/Backup/in"))
        #expect(r.resolve("/Volumes/Backup") == .available("/Volumes/Backup"))
    }

    @Test func aMissingVolumeIsUnmountedAndNamesTheDisk() {
        #expect(resolver([vol("Inny")]).resolve("/Volumes/Backup/in") == .unmounted(volumeName: "Backup"))
    }

    @Test func aDifferentDiskUnderTheKnownNameIsNeverTrusted() {
        // ktoś podłączył inny dysk o tej samej nazwie: nie wolno na nim uruchamiać reguł
        let r = resolver([vol("Backup", uuid: "OBCY")], known: ["Backup": "U1"])
        #expect(r.resolve("/Volumes/Backup/in") == .unmounted(volumeName: "Backup"))
    }

    @Test func theSameDiskWithoutAStoredIdentityIsAcceptedButAKnownIdentityNeedsAMatchingUUID() {
        #expect(resolver([vol("Backup", uuid: "U1")], known: [:]).resolve("/Volumes/Backup/x") == .available("/Volumes/Backup/x"))
        #expect(resolver([vol("Backup", uuid: nil)], known: ["Backup": "U1"]).resolve("/Volumes/Backup/x") == .unmounted(volumeName: "Backup"))   // znana tożsamość, a ten dysk UUID nie podaje
    }

    @Test func macOSRenamedMountPointIsFollowedOnlyWithProofOfIdentity() {
        // /Volumes/Backup była zajęta, więc system zamontował ten sam dysk jako „Backup 1” albo „Backup-1”
        for mounted in ["Backup 1", "Backup-1", "Backup 12"] {
            let r = resolver([vol(mounted, uuid: "U1")], known: ["Backup": "U1"])
            #expect(r.resolve("/Volumes/Backup/in/x") == .relocated(from: "/Volumes/Backup/in/x", to: "/Volumes/\(mounted)/in/x"), "\(mounted)")
        }
    }

    @Test func aSimilarlyNamedButDifferentDiskIsNotFollowed() {
        let wrongUUID = resolver([vol("Backup 1", uuid: "OBCY")], known: ["Backup": "U1"])
        #expect(wrongUUID.resolve("/Volumes/Backup/in") == .unmounted(volumeName: "Backup"))
        let noProof = resolver([vol("Backup 1", uuid: "U1")], known: [:])                // bez zapisanej tożsamości nie zgadujemy
        #expect(noProof.resolve("/Volumes/Backup/in") == .unmounted(volumeName: "Backup"))
        let notASuffix = resolver([vol("Backup Copy", uuid: "U1")], known: ["Backup": "U1"])   // sufiks musi być liczbą
        #expect(notASuffix.resolve("/Volumes/Backup/in") == .unmounted(volumeName: "Backup"))
        for odd in ["Backup--1", "Backup-+1", "Backup -1", "Backup 1.5", "Backup "] {          // sufiks to wyłącznie cyfry
            #expect(resolver([vol(odd, uuid: "U1")], known: ["Backup": "U1"]).resolve("/Volumes/Backup/in") == .unmounted(volumeName: "Backup"), "\(odd)")
        }
        let noUUID = resolver([vol("Backup 1", uuid: nil)], known: ["Backup": "U1"])
        #expect(noUUID.resolve("/Volumes/Backup/in") == .unmounted(volumeName: "Backup"))
    }

    @Test func theExactMountPointWinsOverARenamedOne() {
        let r = resolver([vol("Backup 1", uuid: "U1"), vol("Backup", uuid: "U1")], known: ["Backup": "U1"])
        #expect(r.resolve("/Volumes/Backup/in") == .available("/Volumes/Backup/in"))
    }

    @Test func volumeNamesWithSpacesAndUnicodeWork() {
        let r = resolver([vol("Dysk Zewnętrzny", uuid: "U1")])
        #expect(r.resolve("/Volumes/Dysk Zewnętrzny/Pobrane") == .available("/Volumes/Dysk Zewnętrzny/Pobrane"))
    }

    @Test func systemVolumeAliasesAreNotOnAnExternalVolume() {
        // „Macintosh HD” jest dyskiem systemowym podlinkowanym w /Volumes: zawsze dostępny, jeśli jest na liście
        let r = resolver([vol("Macintosh HD", uuid: "SYS", at: "/")])
        #expect(r.resolve("/Volumes/Macintosh HD/Users") == .available("/Volumes/Macintosh HD/Users"))
    }

    @Test func systemListingReturnsAtLeastTheBootVolumeAndNeverCrashes() {
        let volumes = SystemVolumeListing().mountedVolumes()
        #expect(volumes.contains { $0.mountPoint == "/" })
        #expect(volumes.allSatisfy { !$0.name.isEmpty && $0.mountPoint.hasPrefix("/") })
    }
}
