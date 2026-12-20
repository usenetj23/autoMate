/// Granica z systemem: odczyt stanu połączeń VPN i powiadomienia o jego zmianach.
/// W produkcji implementuje to `SystemVPNProvider`; w testach — atrapa.
public protocol VPNConnectionProviding: Sendable {
    /// Aktualny stan wszystkich usług VPN. Może być wołane z dowolnego wątku.
    func snapshot() -> VPNSnapshot

    /// Rozpoczyna nasłuch. `onChange` jest wołane po każdej zmianie, która może wpłynąć na migawkę
    /// (status połączenia, lista usług, trasy); nigdy synchronicznie z wnętrza `snapshot()`.
    /// Rzuca `SourceError`, gdy nasłuchu nie da się założyć.
    func start(onChange: @escaping @Sendable () -> Void) throws

    func stop()
}
