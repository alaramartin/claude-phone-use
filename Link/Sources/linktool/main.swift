import Foundation
import Link

RSDCommands.register()
PairingCommands.register()
let arguments = Array(CommandLine.arguments.dropFirst())
await Tool.run(arguments)
