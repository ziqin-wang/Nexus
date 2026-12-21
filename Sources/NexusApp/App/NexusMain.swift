import SwiftUI

/// Entry point. `--network-lab` (or `--network-lab-render <dir>`) starts the network observation
/// developer preview instead of the app; without those arguments the app starts exactly as before.
@main
enum NexusMain {
    @MainActor
    static func main() {
        let args = CommandLine.arguments
        if args.contains("--network-lab") || args.contains("--network-lab-render") {
            NetworkLabApp.main()
        } else {
            NexusApp.main()
        }
    }
}
