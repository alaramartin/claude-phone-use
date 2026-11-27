import Foundation
import Link

RSDCommands.register()
let arguments = Array(CommandLine.arguments.dropFirst())
await Tool.run(arguments)
