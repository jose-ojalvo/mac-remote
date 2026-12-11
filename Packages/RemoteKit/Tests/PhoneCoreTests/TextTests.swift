import Foundation
@testable import PhoneCore
import RemoteKit
import Testing

/// Texts built from the Mac's data. Tests have no translations, so the texts stay Spanish
/// in both languages; what changes with the language is the numbers.
@Suite("Texts")
struct TextTests {
    let languages: [AppLanguage] = [.es, .en]

    @Test(arguments: [AppLanguage.es, .en])
    func batteryTexts(_ language: AppLanguage) {
        inLanguage(language) {
            let discharging = MacStatus.Battery(level: 15, isCharging: false, onACPower: false, minutesRemaining: 135)
            #expect(StatusText.batteryDetail(discharging) == "Quedan 2 h 15 min")
            #expect(StatusText.batteryValue(discharging) == "15 %")
            #expect(StatusText.batteryIsLow(discharging))
            #expect(StatusText.batterySymbol(discharging) == "battery.25percent")
            let plugged = MacStatus.Battery(level: 15, isCharging: false, onACPower: true, minutesRemaining: nil)
            #expect(StatusText.batteryDetail(plugged) == "Enchufado")
            #expect(!StatusText.batteryIsLow(plugged))
            let charging = MacStatus.Battery(level: 50, isCharging: true, onACPower: true, minutesRemaining: nil)
            #expect(StatusText.batteryDetail(charging) == "Cargando")
            #expect(StatusText.batterySymbol(charging) == "battery.100percent.bolt")
            let unknown = MacStatus.Battery(level: 100, isCharging: false, onACPower: false, minutesRemaining: nil)
            #expect(StatusText.batteryDetail(unknown) == "Con batería")
        }
    }

    @Test func batterySymbolsFollowTheLevel() {
        let symbols = [5, 30, 50, 80, 95].map {
            StatusText.batterySymbol(MacStatus.Battery(level: $0, isCharging: false, onACPower: false, minutesRemaining: nil))
        }
        #expect(symbols == ["battery.0percent", "battery.25percent", "battery.50percent", "battery.75percent", "battery.100percent"])
    }

    @Test(arguments: [AppLanguage.es, .en])
    func cpuMemoryAndDisk(_ language: AppLanguage) {
        inLanguage(language) {
            let status = MacStatus.sample()
            #expect(StatusText.cpuValue(0.424) == "42 %")
            #expect(StatusText.cpuDetail == "En uso")
            #expect(StatusText.cpuIsBusy(0.9))
            #expect(!StatusText.cpuIsBusy(0.85))
            #expect(StatusText.memoryFraction(status) == 0.5)
            #expect(StatusText.memoryValue(status) == StatusText.bytes(8 << 30))
            #expect(StatusText.memoryDetail(status) == "de \(StatusText.bytes(16 << 30))")
            #expect(abs(StatusText.diskFraction(status) - 0.9) < 0.0001)
            #expect(!StatusText.diskIsAlmostFull(status))
            #expect(StatusText.diskValue(status) == StatusText.bytes(100_000_000_000))
            #expect(StatusText.diskDetail(status).hasPrefix("libres de "))
            var full = status
            full.diskFree = 1
            #expect(StatusText.diskIsAlmostFull(full))
            var empty = status
            empty.diskTotal = 0
            empty.diskFree = 0
            #expect(StatusText.diskFraction(empty) == 1)
        }
    }

    @Test(arguments: [AppLanguage.es, .en])
    func uptime(_ language: AppLanguage) {
        inLanguage(language) {
            #expect(StatusText.uptime(3_700) == "Encendido hace 1 h 1 min")
            #expect(StatusText.uptime(2 * 86_400 + 3 * 3_600 + 59) == "Encendido hace 2 d 3 h")
        }
    }

    @Test(arguments: [AppLanguage.es, .en])
    func actionResults(_ language: AppLanguage) {
        inLanguage(language) {
            #expect(ActionResultText.status(.done("a")) == "Hecho")
            #expect(ActionResultText.status(.done("a", exitCode: -1)) == "No se pudo ejecutar")
            #expect(ActionResultText.status(.done("a", exitCode: 137)) == "Tardó demasiado y se detuvo")
            #expect(ActionResultText.status(.done("a", exitCode: 126)) == "Sin permiso para ejecutarlo")
            #expect(ActionResultText.status(.done("a", exitCode: 127)) == "No se encontró el comando")
            #expect(ActionResultText.status(.done("a", exitCode: 3)) == "Terminó con un error (código 3)")
            #expect(ActionResultText.duration(0.2) == "En menos de un segundo")
            #expect(ActionResultText.duration(2.25) == "En 2.2 s" || ActionResultText.duration(2.25) == "En 2.3 s")
            #expect(ActionResultText.duration(125) == "En 2 min 5 s")
            #expect(ActionResultText.empty(succeeded: true) == "La acción no devolvió nada.")
            #expect(ActionResultText.empty(succeeded: false) == "La acción no dio más detalles.")
            #expect(ActionResultText.raw("") == "Sin salida.")
            #expect(ActionResultText.raw("x") == "x")
        }
    }

    @Test(arguments: [AppLanguage.es, .en])
    func restartWarnings(_ language: AppLanguage) {
        inLanguage(language) {
            #expect(DashboardText.restartWarning(fileVault: true).hasPrefix("FileVault está activado"))
            #expect(DashboardText.restartWarning(fileVault: false).contains("inicio de sesión automático"))
            #expect(DashboardText.restartWarning(fileVault: nil).contains("(con FileVault, seguro)"))
        }
    }

    @Test(arguments: [AppLanguage.es, .en])
    func trashTexts(_ language: AppLanguage) {
        inLanguage(language) {
            let startup = Trash(volume: "/", title: "Macintosh HD (arranque)", bytes: 2_000_000)
            let empty = Trash(volume: "/Volumes/Datos", title: "Datos", bytes: 0)
            #expect(TrashText.volumeName(startup.title) == "Macintosh HD")
            #expect(TrashText.volumeName("Datos") == "Datos")
            #expect(TrashText.size(2_000_000) == ByteCountFormatter.string(fromByteCount: 2_000_000, countStyle: .file))
            #expect(TrashText.confirmationTitle(startup) == "¿Vaciar la papelera de Macintosh HD?")
            #expect(TrashText.button(empty) == "La papelera está vacía")
            #expect(TrashText.button(startup) == "Vaciar la papelera · \(TrashText.size(2_000_000))")
            #expect(TrashText.accessibilityLabel(empty) == "La papelera de Datos está vacía")
            #expect(TrashText.accessibilityLabel(startup) == "Vaciar la papelera de Macintosh HD, libera \(TrashText.size(2_000_000))")
            let freed = "Liberados \(TrashText.size(2_000_000))"
            #expect(TrashText.emptied(TrashEmptied(freed: 2_000_000, remainingItems: 0)) == freed)
            #expect(TrashText.emptied(TrashEmptied(freed: 2_000_000, remainingItems: 1))
                == freed + ". 1 elemento no se pudo borrar (en uso o sin permiso).")
            #expect(TrashText.emptied(TrashEmptied(freed: 2_000_000, remainingItems: 3))
                == freed + ". 3 elementos no se pudieron borrar (en uso o sin permiso).")
        }
    }

    @Test(arguments: [AppLanguage.es, .en])
    func connectionPhases(_ language: AppLanguage) {
        inLanguage(language) {
            #expect(ConnectionPhase.idle.label == "Sin conectar")
            #expect(ConnectionPhase.reachingServer.label == "Buscando el servidor…")
            #expect(ConnectionPhase.macOffline.label == "Mac no disponible")
            #expect(ConnectionPhase.connecting.label == "Conectando…")
            #expect(ConnectionPhase.connected.label == "Conectado")
            #expect(ConnectionPhase.failed("Revocado").label == "Revocado")
            #expect(ConnectionPhase.connecting.isInProgress)
            #expect(ConnectionPhase.reachingServer.isInProgress)
            #expect(!ConnectionPhase.connected.isInProgress)
        }
    }

    @Test func pairedMacsAreIdentifiedByTheirKey() {
        #expect(PairedMac.sample.id == DeviceIdentity.deviceID(for: PairedMac.sample.publicKey))
    }
}
