import Foundation

/// The entry point of `FabricBench`: runs the command line and exits with its status.
@main
private enum FabricBenchMain {
    /// Runs `CommandLine.arguments` after the program name.
    static func main() async {
        exit(await BenchTool.run(arguments: Array(CommandLine.arguments.dropFirst())).rawValue)
    }
}
