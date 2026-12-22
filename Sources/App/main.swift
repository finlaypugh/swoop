import Foundation

// Entry point.
switch LaunchMode(arguments: CommandLine.arguments) {
case .selfTest:
    // Starts no process, asks for no permission and sends no input.
    let problems = SelfTest.problems(bundleID: Bundle.main.bundleIdentifier, info: Bundle.main.infoDictionary ?? [:])
        + SelfTest.moduleProblems()
    guard problems.isEmpty else {
        print("SWOOP SELF-TEST FAILED: " + problems.joined(separator: "; "))
        exit(1)
    }
    print("SWOOP SELF-TEST OK")
    exit(0)
case .app:
    MainActor.assumeIsolated { SwoopApp.run() }
}
