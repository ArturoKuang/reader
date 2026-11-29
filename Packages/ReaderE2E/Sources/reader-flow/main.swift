import Foundation
import ReaderE2ECore

@main
struct ReaderFlowMain {
    static func main() {
        let code = ReaderFlowCLI.run(arguments: Array(CommandLine.arguments.dropFirst()))
        exit(code)
    }
}
