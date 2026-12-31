import Foundation

enum HostAddress {
    /// A name or an IPv4 address, with or without a port. The host listens on IPv4 only.
    static func valid(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces), p = t.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...2).contains(p.count), let host = p.first, !host.isEmpty, host.count <= 253 else { return false }
        if p.count == 2 { guard let n = UInt16(p[1]), n > 0 else { return false } }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        // Digits only: then it has to be a complete IPv4 address
        if labels.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) { return labels.count == 4 && labels.allSatisfy { UInt8($0) != nil } }
        return labels.allSatisfy { l in !l.isEmpty && l.count <= 63 && l.first != "-" && l.last != "-" && l.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" } }
    }
}
