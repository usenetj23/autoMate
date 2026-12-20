/// Wykonawca akcji (Action Bridge). Silnik woła go po kolei dla akcji jednej reguły;
/// akcje różnych reguł mogą wykonywać się równolegle.
public protocol ActionRunning: Sendable {
    func run(_ action: ActionSpec, forRule rule: String) async
}
