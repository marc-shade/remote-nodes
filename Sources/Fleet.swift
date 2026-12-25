import Foundation

func validHost(_ value: String) -> Bool {
    guard !value.isEmpty, value.utf8.count <= 253, !value.hasPrefix("-") else { return false }
    if value.contains(":") {
        var address = in6_addr()
        return inet_pton(AF_INET6, value, &address) == 1
    }
    return value.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
        !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-" &&
        label.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }
}
