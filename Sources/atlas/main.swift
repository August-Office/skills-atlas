import AtlasCLI
import Foundation

exit(await AtlasCommandLine.run(Array(CommandLine.arguments.dropFirst())))
