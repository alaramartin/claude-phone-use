import Foundation

/// The Mac test tool's commands. Each subcommand lives with the layer it tests.
public enum Tool {
    public static var commands: [String: ([String]) async -> Void] = [:]

    public static func run(_ arguments: [String]) async {
        guard let name = arguments.first, let command = commands[name] else {
            print("linktool <command>: " + commands.keys.sorted().joined(separator: ", "))
            return
        }
        await command(Array(arguments.dropFirst()))
    }
}
