import SwiftUI
import AppKit

/// One binary, two modes: the window app by default, the terminal tool with --cli.
@main
enum Entry {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        let cliFlags: Set<String> = ["--cli", "--json", "--csv", "--watch", "--help", "-h"]
        if args.contains(where: { cliFlags.contains($0) }) {
            CLI.run(args)
        } else {
            WiFiScannerApp.main()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct WiFiScannerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("Wi-Fi Scanner") {
            ContentView()
                .frame(minWidth: 1000, minHeight: 680)
        }
    }
}
