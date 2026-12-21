import Foundation
import Testing
@testable import AutoMateFiles

@Suite struct ExternalCodeSafetyTests {
    @Test func aScriptOthersCanChangeIsRefusedAndAShebangScriptRunsItself() throws {
        let box = try FSBox(); defer { box.cleanup() }
        let script = try box.file("skrypty/a.py", "#!/usr/bin/python3\nprint(1)\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: box.path("skrypty"))
        #expect(ExternalCodeSafety.problem(atPath: script) == nil)
        #expect(ExternalCodeSafety.runsItself(script))

        try FileManager.default.setAttributes([.posixPermissions: 0o720], ofItemAtPath: script)
        #expect(ExternalCodeSafety.problem(atPath: script) != nil)                              // grupa może podmienić treść
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: box.path("skrypty"))
        #expect(ExternalCodeSafety.problem(atPath: script) != nil)                              // inni mogą podmienić plik w folderze

        let plain = try box.file("b.sh", "echo hi\n")
        #expect(!ExternalCodeSafety.runsItself(plain))                                          // bez `#!` i bez +x: przez powłokę
    }

    @Test func aLinkToAScriptInAnOpenFolderAndAnOpenInterpreterAreRefused() throws {
        let box = try FSBox(); defer { box.cleanup() }
        let open = try box.file("otwarty/x.sh", "echo hi\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: open)
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: box.path("otwarty"))
        try FileManager.default.createDirectory(atPath: box.path("bezpieczny"), withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: box.path("bezpieczny"))
        let link = box.path("bezpieczny/x.sh")
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: open)
        #expect(ExternalCodeSafety.problem(atPath: link) != nil)                                // cel dowiązania w folderze dla wszystkich

        let interpreter = try box.file("otwarty/python", "")
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: interpreter)
        let script = try box.file("bezpieczny/y.py", "#!\(interpreter) -u\nprint(1)\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script)
        #expect(ExternalCodeSafety.interpreter(of: script) != nil)
        #expect(ExternalCodeSafety.problem(atPath: script) != nil)                              // interpreter do podmiany
        let system = try box.file("bezpieczny/z.py", "#!/usr/bin/python3\nprint(1)\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: system)
        #expect(ExternalCodeSafety.problem(atPath: system) == nil)
    }
}
