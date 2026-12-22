import Foundation

// Entry point. Full assembly arrives in a later task; for now the binary
// only answers the self-test flag so the packaged app can be checked.
if CommandLine.arguments.contains("--self-test") {
    print("SWOOP SELF-TEST OK")
    exit(0)
}

print("Swoop is not assembled yet")
exit(0)
