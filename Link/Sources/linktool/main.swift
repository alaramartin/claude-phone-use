import Foundation
import Link

let arguments = Array(CommandLine.arguments.dropFirst())
await Tool.run(arguments)
