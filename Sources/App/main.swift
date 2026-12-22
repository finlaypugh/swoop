import Foundation

// Entry point. Full assembly arrives in a later task; for now the binary only checks its own packaging.
switch LaunchMode(arguments: CommandLine.arguments) {
case .selfTest:
    let problems = SelfTest.problems(bundleID: Bundle.main.bundleIdentifier, info: Bundle.main.infoDictionary ?? [:])
    guard problems.isEmpty else {
        print("SWOOP SELF-TEST FAILED: " + problems.joined(separator: "; "))
        exit(1)
    }
    print("SWOOP SELF-TEST OK")
    exit(0)
case .app:
    print("Swoop is not assembled yet")
    exit(1)
}
