import Foundation
import UpdateKit

do {
    try await UpdateTransaction.runHelper(arguments: CommandLine.arguments)
} catch {
    NSLog("UPDATE helper failed: %@", String(describing: error))
    exit(1)
}
