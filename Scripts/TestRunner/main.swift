// Minimal Swift Testing host for Command Line Tools environments.
import Foundation
import Testing

@main
struct NexusTestRunner {
    static func main() async {
        guard CommandLine.arguments.count > 1 else {
            FileHandle.standardError.write(Data("usage: nexus-test-runner <test-bundle-binary>\n".utf8))
            exit(2)
        }
        guard dlopen(CommandLine.arguments[1], RTLD_NOW) != nil else {
            FileHandle.standardError.write(Data("failed to load test bundle: \(String(cString: dlerror()))\n".utf8))
            exit(2)
        }
        let code: CInt = await Testing.__swiftPMEntryPoint(passing: nil)
        exit(code)
    }
}
