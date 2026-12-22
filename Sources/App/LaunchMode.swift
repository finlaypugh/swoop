/// What the program was started to do.
enum LaunchMode: Equatable {
    /// Check the packaged app and exit.
    case selfTest
    /// Run as the menu bar app.
    case app

    init(arguments: [String]) {
        self = arguments.dropFirst().contains("--self-test") ? .selfTest : .app
    }
}
