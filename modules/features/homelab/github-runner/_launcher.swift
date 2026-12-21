import Darwin
import Foundation

guard CommandLine.arguments.count == 2 else {
    fputs("usage: GitHubRunner <instance>\n", stderr)
    exit(2)
}

let instance = CommandLine.arguments[1]
let valid = instance.unicodeScalars.allSatisfy {
    CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_"
}
guard !instance.isEmpty && valid else {
    fputs("GitHubRunner: invalid instance name\n", stderr)
    exit(2)
}

let script = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".config/github-runner/instances/\(instance)")
    .path

guard FileManager.default.isExecutableFile(atPath: script) else {
    fputs("GitHubRunner: missing executable \(script)\n", stderr)
    exit(1)
}

let child = Process()
child.executableURL = URL(fileURLWithPath: script)

signal(SIGTERM, SIG_IGN)
signal(SIGINT, SIG_IGN)

let forward: (Int32) -> DispatchSourceSignal = { sig in
    let src = DispatchSource.makeSignalSource(signal: sig, queue: .global())
    src.setEventHandler {
        let pid = child.processIdentifier
        if pid > 0 {
            kill(pid, sig)
        }
    }
    src.resume()
    return src
}

let termSource = forward(SIGTERM)
let intSource = forward(SIGINT)

do {
    try child.run()
} catch {
    fputs("GitHubRunner: failed to launch \(script): \(error)\n", stderr)
    exit(1)
}

child.waitUntilExit()
withExtendedLifetime((termSource, intSource)) {}
exit(child.terminationStatus)
