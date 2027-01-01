import Foundation

/// What a speed test may take. The machines at GitHub are slower, and not equally slow each time.
let enoughTime: Duration = ProcessInfo.processInfo.environment["CI"] == nil ? .seconds(2) : .seconds(10)
