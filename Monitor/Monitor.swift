import Foundation
import PanBarCore

@main
enum Monitor {
    static func main() async {
        do { try await PanBarMonitor.run(Array(CommandLine.arguments.dropFirst())) } catch {
            FileHandle.standardError.write(
                Data(
                    "PanBar monitor failed. Check --check|--once|--run plan.json, local state, HTTPS webhook and market connectivity.\n"
                        .utf8))
            exit(1)
        }
    }
}
