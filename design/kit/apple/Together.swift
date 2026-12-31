/// Several volumes that move together, all by the same amount, so the difference one has set stays. One that is quieter goes down to nothing and waits there; when the others come back up it follows at its old distance.
/// They all stop where the first of them has to: at 100, or at the limit of the computer's speakers. Leave out what is muted or lost. The same in every language, checked with design/kit/test/together.txt
struct Together: Equatable, Sendable {
    /// Where each one would be if nothing stopped it at the bottom
    private(set) var want: [Double]
    private let tops: [Double]
    /// volumes, and how far each may go right now: its limit while it is below it, otherwise 100
    init(_ volumes: [Double], tops: [Double]? = nil) { want = volumes; self.tops = tops ?? volumes.map { _ in 100 } }
    /// Someone changed only this one
    mutating func set(_ i: Int, _ v: Double) { want[i] = v }
    /// A finger takes hold of this one: it starts from what it shows
    mutating func grab(_ i: Int) { want[i] = max(0, want[i]) }
    /// That finger wants it here. Gives back what each of them shows now
    @discardableResult mutating func move(_ i: Int, to: Double) -> [Int] {
        let room = zip(tops, want).map { $0 - $1 }.min() ?? 0, d = max(-want[i], min(room, to - want[i]))
        want = want.map { $0 + d }; return shown
    }
    var shown: [Int] { want.map { Int((max(0, $0) + 0.5).rounded(.down)) } }
}
