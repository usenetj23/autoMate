import Foundation

/// Sygnał dla procesu razem z jego potomkami. `Process` (NSTask) uruchamia dziecko jako lidera nowej grupy procesów
/// (pgid = pid, sprawdzone), więc przekroczony czas skryptu kończy też to, co skrypt uruchomił (`sleep`, `curl`, potoki).
/// Gdy dziecko nie jest liderem grupy (inny sposób uruchomienia), sygnał idzie tylko do niego: nigdy do grupy autoMate.
public enum ProcessGroup {
    public static func signal(_ pid: pid_t, _ signal: Int32) {
        guard pid > 0 else { return }
        if getpgid(pid) == pid, pid != getpgrp() {
            killpg(pid, signal)
        } else {
            kill(pid, signal)
        }
    }
}
