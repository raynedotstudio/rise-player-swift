import Foundation

/// A version as people see it. Every part of Rise Player has its own, made of the year, the month and a build number:
/// `27.1.100` is `27.1 Experimental`, `27.1.101` is `27.1 Experimental 1`, `27.1.201` is `27.1 Preview 1`, `27.1.300` is `27.1`
/// and `27.1.301` is `27.1.1`. One that is numbered in another way stays as it is.
///
/// This is `shown_version` in the core's `rise-core/src/files.rs`, and the first experimental one, which only this app has. The core isn't
/// asked, as it may be the one that is to be told about.
func shownVersion(_ version: String) -> String {
    var numbers = version.split(separator: ".", omittingEmptySubsequences: false).map { UInt32($0) }
    if numbers.count == 4, numbers[3] == 0 { numbers.removeLast() }
    guard numbers.count == 3, let year = numbers[0], let month = numbers[1], let build = numbers[2], year >= 27, (1...12).contains(month) else { return version }
    let name = "\(year).\(month)"
    switch build {
    case 100: return name + " Experimental"
    case 101...199: return name + " Experimental \(build - 100)"
    case 201...299: return name + " Preview \(build - 200)"
    case 300: return name
    case 301...: return name + ".\(build - 300)"
    default: return version
    }
}
