import RemoteKit
import SwiftUI

struct DashboardView: View {
    @Bindable var model: AppModel
    let connection: MacConnection
    let mac: PairedMac

    @State private var runningAction: String?
    @State private var result: ActionResult?
    @State private var pendingConfirmation: PendingConfirmation?
    @State private var errorMessage: String?
    @State private var confirmForget = false
    @State private var notice: String?
    @State private var showScreen = false
    @State private var toolSheet: ToolSheet?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    ConnectionBanner(phase: connection.phase, status: connection.status)

                    if let notice {
                        Label(notice, systemImage: "checkmark.circle.fill")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.green)
                            .accessibilityIdentifier("notice")
                            .transition(.opacity)
                    }

                    if let status = connection.status {
                        // Offline, the last data is shown dimmed so it isn't mistaken for current data.
                        StatusGrid(status: status, open: connection.phase == .connected ? { toolSheet = $0 } : nil)
                            .opacity(connection.phase == .connected ? 1 : 0.45)
                    } else if connection.phase == .connected {
                        ProgressView().frame(maxWidth: .infinity)
                    }

                    if connection.phase == .connected {
                        Button {
                            showScreen = true
                        } label: {
                            Label("Ver pantalla", systemImage: "display")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .prominentButtonStyle()
                        .accessibilityIdentifier("screen.open")
                        AudioControls(connection: connection)
                        // Only if you've added your own actions on the Mac.
                        if !connection.actions.isEmpty { actionsSection }
                        systemSection
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(connection.status?.hostName ?? mac.name)
            .refreshable { await connection.refresh() }
            .toolbar {
                Menu {
                    LanguagePicker(language: $model.language)
                    Button("Olvidar este Mac", systemImage: "trash", role: .destructive) { confirmForget = true }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("Más opciones")
                .accessibilityIdentifier("moreMenu")
                .confirmationDialog("¿Olvidar \(mac.name)?", isPresented: $confirmForget, titleVisibility: .visible) {
                    Button("Olvidar", role: .destructive) { model.forget(mac) }
                } message: {
                    Text("Tendrás que volver a escanear el código QR para conectarte. Si el Mac está encendido, también dejará de aceptar este iPhone; si no, bórralo luego desde su menú.")
                }
            }
            .fullScreenCover(isPresented: $showScreen) {
                ScreenView(connection: connection)
            }
            .sheet(item: $toolSheet) { sheet in
                MacToolSheet(connection: connection, kind: sheet)
            }
            .sheet(item: $result) { result in
                ActionResultView(result: result, title: connection.actions.first { $0.id == result.actionID }?.title)
            }
            .alert("No se pudo completar", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("Vale", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    // MARK: - Quick actions

    private var actionsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Acciones rápidas")
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(connection.actions) { action in
                        Button {
                            if action.confirm {
                                pendingConfirmation = PendingConfirmation(
                                    source: "action.\(action.id)",
                                    title: action.title, message: L("Se ejecutará en el Mac."), buttonTitle: L("Ejecutar")
                                ) { await run(action) }
                            } else {
                                Task { await run(action) }
                            }
                        } label: {
                            ActionTile(action: action, isRunning: runningAction == action.id)
                        }
                        .buttonStyle(.plain)
                        .disabled(runningAction != nil)
                        .confirmation(for: "action.\(action.id)", pending: $pendingConfirmation)
                        .accessibilityIdentifier("action.\(action.id)")
                    }
                }
        }
    }

    private func run(_ action: QuickAction) async {
        runningAction = action.id
        defer { runningAction = nil }
        do {
            result = try await connection.run(action)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - System

    private var systemSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 0) {
                Toggle(isOn: Binding(
                    get: { connection.status?.keepAwake ?? false },
                    set: { enabled in Task { await perform(.setKeepAwake(enabled)) } }
                )) {
                    Label("Mantener despierto", systemImage: "cup.and.saucer")
                }
                .padding(.vertical, 12)
                .accessibilityIdentifier("keepAwake")

                Divider()
                lidClosedRow
                Divider()
                SystemRow(title: "Bloquear pantalla", symbol: "lock") {
                    Task { await perform(.lockScreen, done: L("Pantalla bloqueada")) }
                }
                .accessibilityIdentifier("system.lock")
                Divider()
                SystemRow(title: "Apagar la pantalla", symbol: "display") {
                    Task { await perform(.sleepDisplay, done: L("Pantalla apagada")) }
                }
                .accessibilityIdentifier("system.sleepDisplay")
                Divider()
                SystemRow(title: "Reiniciar", symbol: "arrow.clockwise", role: .destructive) {
                    pendingConfirmation = PendingConfirmation(
                        source: "system.restart",
                        title: L("¿Reiniciar el Mac?"),
                        message: Self.restartWarning(fileVault: connection.status?.fileVault),
                        buttonTitle: L("Reiniciar")
                    ) { await perform(.restart, done: L("Reiniciando el Mac…")) }
                }
                .confirmation(for: "system.restart", pending: $pendingConfirmation)
                .accessibilityIdentifier("system.restart")
            }
            .padding(.horizontal, 16)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        }
    }

    /// With FileVault, after a restart the Mac stays on the unlock screen: nobody can
    /// get back in remotely until the password is typed in front of it.
    static func restartWarning(fileVault: Bool?) -> String {
        switch fileVault {
        case true?:
            L("FileVault está activado: tras reiniciar, el Mac se quedará pidiendo la contraseña y no podrás volver a conectarte hasta que alguien la escriba delante de él. Las apps abiertas se cerrarán.")
        case false?:
            L("Se cerrarán las apps abiertas. Mac Remote volverá al iniciarse sesión: solo si el Mac tiene activado el inicio de sesión automático; si no, alguien tendrá que hacerlo delante.")
        case nil:
            L("Se cerrarán las apps abiertas. Puede que no puedas volver a conectarte hasta que alguien inicie sesión delante del Mac (con FileVault, seguro).")
        }
    }

    @ViewBuilder
    private var lidClosedRow: some View {
        switch connection.status?.lidClosed {
        case .on?, .off?:
            Toggle(isOn: Binding(
                get: { connection.status?.lidClosed == .on },
                set: { enabled in
                    if enabled {
                        pendingConfirmation = PendingConfirmation(
                            source: "lidClosed",
                            title: L("¿Activar el modo tapa cerrada?"),
                            message: L("Experimental. El Mac no se dormirá nunca, ni con la tapa cerrada: no lo dejes en una funda o mochila, puede calentarse. Se apaga solo si la batería baja del \(LidClosedPolicy.minimumBattery) % sin cargador. Con la tapa cerrada macOS apaga la pantalla integrada: para verla en remoto hace falta un monitor o un adaptador HDMI de pantalla virtual."),
                            buttonTitle: L("Activar")
                        ) { await perform(.setLidClosedMode(true), done: L("Modo tapa cerrada activado")) }
                    } else {
                        Task { await perform(.setLidClosedMode(false), done: L("Modo tapa cerrada desactivado")) }
                    }
                }
            )) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tapa cerrada")
                        Text("Experimental").font(.caption).foregroundStyle(.orange)
                    }
                } icon: {
                    Image(systemName: "laptopcomputer")
                }
            }
            .padding(.vertical, 12)
            .confirmation(for: "lidClosed", pending: $pendingConfirmation)
            .accessibilityIdentifier("lidClosed")
        default:
            VStack(alignment: .leading, spacing: 2) {
                Label("Tapa cerrada (experimental)", systemImage: "laptopcomputer")
                Text("Con la tapa cerrada el Mac se duerme. Para evitarlo, activa el modo en el Mac: Ajustes de Mac Remote → Experimental.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 12)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("lidClosed.unavailable")
        }
    }

    private func perform(_ request: ControlRequest, done: String? = nil) async {
        do {
            try await connection.perform(request)
            if let done { show(done) }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func show(_ text: String) {
        withAnimation { notice = text }
        Task {
            try? await Task.sleep(for: .seconds(3))
            withAnimation { if notice == text { notice = nil } }
        }
    }
}

// MARK: - Components

private struct PendingConfirmation {
    /// The control that requested it: the dialog appears next to it (on iOS 26 it's anchored to its source).
    let source: String
    let title: String
    let message: String
    let buttonTitle: String
    let run: () async -> Void
}

private struct SectionTitle: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }

    var body: some View {
        Text(text).font(.title3.weight(.semibold))
    }
}

private struct ConnectionBanner: View {
    let phase: MacConnection.Phase
    let status: MacStatus?

    var body: some View {
        HStack(spacing: 10) {
            if phase == .connecting || phase == .reachingServer {
                ProgressView().controlSize(.small)
            } else {
                Circle().fill(color).frame(width: 9, height: 9)
            }
            Text(phase.label).font(.subheadline.weight(.medium))
                .accessibilityIdentifier("connection.phase")
            Spacer()
            if phase == .connected, let status {
                Text(status.model).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemGroupedBackground), in: Capsule())
    }

    private var color: Color {
        switch phase {
        case .connected: .green
        case .macOffline, .failed: .red
        default: .orange
        }
    }
}

private struct StatusGrid: View {
    let status: MacStatus
    /// Opens a card's detail (nil when offline: then they can't be tapped).
    let open: ((ToolSheet) -> Void)?

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            if let battery = status.battery {
                tappable(.battery, id: "status.battery") {
                    MetricCard(
                        title: "Batería", symbol: batterySymbol(battery),
                        value: "\(battery.level) %", detail: batteryDetail(battery),
                        fraction: Double(battery.level) / 100, tint: battery.level <= 20 && !battery.onACPower ? .red : .green,
                        opensDetail: open != nil
                    )
                }
            }
            tappable(.processes, id: "status.cpu") {
                MetricCard(
                    title: "CPU", symbol: "cpu", value: "\(Int((status.cpuUsage * 100).rounded())) %",
                    detail: L("En uso"), fraction: status.cpuUsage, tint: status.cpuUsage > 0.85 ? .orange : .blue,
                    opensDetail: open != nil
                )
            }
            tappable(.memory, id: "status.memory") {
                MetricCard(
                    title: "Memoria", symbol: "memorychip", value: bytes(status.memoryUsed),
                    detail: L("de \(bytes(status.memoryTotal))"),
                    fraction: Double(status.memoryUsed) / Double(max(status.memoryTotal, 1)), tint: .purple,
                    opensDetail: open != nil
                )
            }
            tappable(.disk, id: "status.disk") {
                MetricCard(
                    title: "Disco", symbol: "internaldrive", value: bytes(status.diskFree),
                    detail: L("libres de \(bytes(status.diskTotal))"),
                    fraction: 1 - Double(status.diskFree) / Double(max(status.diskTotal, 1)),
                    tint: Double(status.diskFree) / Double(max(status.diskTotal, 1)) < 0.1 ? .red : .teal,
                    opensDetail: open != nil
                )
            }
        }

        HStack {
            Label(uptime(status.uptime), systemImage: "clock")
            Spacer()
            if let address = status.localAddresses.first {
                Label(address, systemImage: "network")
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func tappable(_ sheet: ToolSheet, id: String, @ViewBuilder card: () -> some View) -> some View {
        if let open {
            Button { open(sheet) } label: { card() }
                .buttonStyle(.plain)
                .accessibilityIdentifier(id)
        } else {
            card()
        }
    }

    private func batterySymbol(_ battery: MacStatus.Battery) -> String {
        if battery.isCharging { return "battery.100percent.bolt" }
        switch battery.level {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    private func batteryDetail(_ battery: MacStatus.Battery) -> String {
        if battery.isCharging { return L("Cargando") }
        if battery.onACPower { return L("Enchufado") }
        if let minutes = battery.minutesRemaining { return L("Quedan \(minutes / 60) h \(minutes % 60) min") }
        return L("Con batería")
    }

    private func bytes(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .memory)
    }

    private func uptime(_ seconds: TimeInterval) -> String {
        let days = Int(seconds) / 86_400
        let hours = Int(seconds) % 86_400 / 3_600
        return days > 0 ? L("Encendido hace \(days) d \(hours) h") : L("Encendido hace \(hours) h \(Int(seconds) % 3_600 / 60) min")
    }
}

private struct MetricCard: View {
    let title: LocalizedStringKey
    let symbol: String
    let value: String
    let detail: String
    let fraction: Double
    let tint: Color
    var opensDetail = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(title, systemImage: symbol)
                Spacer()
                if opensDetail {
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                }
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(.secondary)
            Text(value)
                .font(.title2.weight(.semibold).monospacedDigit())
                .contentTransition(.numericText())
            ProgressView(value: min(max(fraction, 0), 1))
                .tint(tint)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
}

private struct ActionTile: View {
    let action: QuickAction
    let isRunning: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                if isRunning {
                    ProgressView()
                } else {
                    Image(systemName: action.symbol)
                        .font(.title3)
                        .foregroundStyle(.tint)
                }
            }
            .frame(width: 28, height: 28)
            Text(action.title)
                .font(.subheadline.weight(.medium))
                .multilineTextAlignment(.leading)
                .lineLimit(2, reservesSpace: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .contentShape(RoundedRectangle(cornerRadius: 14))
    }
}

private struct SystemRow: View {
    let title: LocalizedStringKey
    let symbol: String
    var role: ButtonRole?
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            HStack {
                Label(title, systemImage: symbol)
                Spacer()
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .foregroundStyle(role == .destructive ? Color.red : Color.primary)
    }
}

extension ActionResult: @retroactive Identifiable {
    public var id: String { "\(actionID)-\(duration)" }
}

private struct ActionResultView: View {
    let result: ActionResult
    let title: String?
    @Environment(\.dismiss) private var dismiss
    @State private var showRaw = false
    @State private var copied = false

    private var output: ActionOutput { ActionOutput(result.output) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    if showRaw {
                        RawOutput(text: result.output)
                    } else {
                        FormattedOutput(output: output, succeeded: result.succeeded)
                    }
                    if result.truncated {
                        Label("La salida era muy larga: se muestran los primeros 16 KB.", systemImage: "scissors")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(20)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(title ?? L("Resultado"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Listo") { dismiss() } }
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button(showRaw ? L("Ver formateado") : L("Ver texto original"),
                               systemImage: showRaw ? "list.bullet.rectangle" : "terminal") {
                            withAnimation { showRaw.toggle() }
                        }
                        .disabled(result.output.isEmpty)
                        Button("Copiar salida", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = result.output
                            copied = true
                        }
                        .disabled(result.output.isEmpty)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Opciones del resultado")
                    .accessibilityIdentifier("result.menu")
                }
            }
            .sensoryFeedback(result.succeeded ? .success : .error, trigger: true)
            .sensoryFeedback(.success, trigger: copied)
        }
        .presentationDetents([.medium, .large])
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: result.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 30))
                .foregroundStyle(result.succeeded ? .green : .orange)
                .symbolEffect(.bounce, value: true)
            VStack(alignment: .leading, spacing: 2) {
                Text(result.succeeded ? L("Hecho") : statusTitle)
                    .font(.headline)
                    .accessibilityIdentifier("result.status")
                Text(durationText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var statusTitle: String {
        switch result.exitCode {
        case -1: L("No se pudo ejecutar")
        case 124, 137, 143: L("Tardó demasiado y se detuvo")
        case 126: L("Sin permiso para ejecutarlo")
        case 127: L("No se encontró el comando")
        default: L("Terminó con un error (código \(Int(result.exitCode)))")
        }
    }

    private var durationText: String {
        let duration = result.duration
        if duration < 1 { return L("En menos de un segundo") }
        if duration < 60 { return String(format: L("En %.1f s"), duration) }
        return L("En \(Int(duration) / 60) min \(Int(duration) % 60) s")
    }
}

/// The parsed output: message, data list, table, JSON or lines.
private struct FormattedOutput: View {
    let output: ActionOutput
    let succeeded: Bool

    var body: some View {
        Group {
            switch output {
            case .empty:
                Text(succeeded ? L("La acción no devolvió nada.") : L("La acción no dio más detalles."))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .card()
            case .message(let text):
                Text(text)
                    .font(.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .card()
            case .keyValues(let pairs):
                KeyValueList(pairs: pairs)
            case .sections(let sections):
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(section.title)
                                .font(.headline)
                                .accessibilityAddTraits(.isHeader)
                            KeyValueList(pairs: section.pairs)
                        }
                    }
                }
            case .table(let table):
                OutputTable(table: table)
            case .json(let text):
                ScrollView(.horizontal) {
                    Text(text)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                }
                .card()
            case .lines(let lines):
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        if line.isEmpty {
                            Spacer().frame(height: 4)
                        } else {
                            Text(line)
                                .font(.callout)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .card()
            }
        }
        .accessibilityIdentifier("result.output")
    }
}

/// «Key: value» as a data sheet; percentages get their bar.
private struct KeyValueList: View {
    let pairs: [ActionOutput.KeyValue]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(pairs.enumerated()), id: \.offset) { index, pair in
                if index > 0 { Divider() }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(pair.key).foregroundStyle(.secondary)
                        Spacer(minLength: 12)
                        Text(pair.value)
                            .fontWeight(.semibold)
                            .monospacedDigit()
                            .multilineTextAlignment(.trailing)
                            .textSelection(.enabled)
                    }
                    if let fraction = ActionOutput.percentage(pair.value) {
                        UsageBar(fraction: fraction)
                    }
                }
                .padding(.vertical, 10)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct UsageBar: View {
    let fraction: Double

    var body: some View {
        ProgressView(value: fraction)
            .tint(fraction >= 0.9 ? .red : fraction >= 0.75 ? .orange : .accentColor)
            .accessibilityHidden(true)
    }
}

/// Table with a fixed header, right-aligned numbers and horizontal scrolling if it doesn't fit.
private struct OutputTable: View {
    let table: ActionOutput.Table

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(table.headers.enumerated()), id: \.offset) { column, header in
                        Text(header)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)
                            .gridColumnAlignment(table.numericColumns.contains(column) ? .trailing : .leading)
                            .padding(.vertical, 8)
                    }
                }
                Divider().gridCellUnsizedAxes(.horizontal)
                ForEach(Array(table.rows.enumerated()), id: \.offset) { index, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { column, cell in
                            cellView(cell, numeric: table.numericColumns.contains(column))
                        }
                    }
                    .padding(.vertical, 8)
                    if index < table.rows.count - 1 {
                        Divider().gridCellUnsizedAxes(.horizontal)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
        }
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder
    private func cellView(_ cell: String, numeric: Bool) -> some View {
        if numeric, let fraction = ActionOutput.percentage(cell) {
            HStack(spacing: 6) {
                ProgressView(value: fraction)
                    .frame(width: 44)
                    .tint(fraction >= 0.9 ? .red : fraction >= 0.75 ? .orange : .accentColor)
                Text(cell).monospacedDigit()
            }
            .font(.callout)
        } else {
            Text(ActionOutput.displayCell(cell))
                .font(.callout)
                .monospacedDigit()
                .fontWeight(numeric ? .medium : .regular)
                .lineLimit(1)
                .textSelection(.enabled)
        }
    }
}

private struct RawOutput: View {
    let text: String

    var body: some View {
        ScrollView(.horizontal) {
            Text(text.isEmpty ? L("Sin salida.") : text)
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
                .accessibilityIdentifier("result.raw")
        }
        .card()
    }
}

private extension View {
    func card() -> some View {
        padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }
}

private extension View {
    /// Confirmation dialog anchored to this control: it appears next to what was tapped,
    /// not at the top of the screen.
    func confirmation(for source: String, pending: Binding<PendingConfirmation?>) -> some View {
        confirmationDialog(
            pending.wrappedValue?.source == source ? pending.wrappedValue?.title ?? "" : "",
            isPresented: Binding(
                get: { pending.wrappedValue?.source == source },
                set: { if !$0 { pending.wrappedValue = nil } }
            ),
            titleVisibility: .visible,
            presenting: pending.wrappedValue
        ) { confirmation in
            Button(confirmation.buttonTitle, role: .destructive) { Task { await confirmation.run() } }
        } message: { confirmation in
            Text(confirmation.message)
        }
    }
}

/// Hear the Mac and lend it the microphone (for example, to take a call on the Mac).
private struct AudioControls: View {
    let connection: MacConnection
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                AudioToggle(
                    title: "Oír el Mac", symbol: "speaker.wave.2.fill", offSymbol: "speaker.slash",
                    isOn: connection.hearingMac, busy: busy
                ) {
                    run { await connection.setHearing(!connection.hearingMac) }
                }
                .accessibilityIdentifier("audio.hear")
                AudioToggle(
                    title: "Micrófono", symbol: "mic.fill", offSymbol: "mic.slash",
                    isOn: connection.talkingToMac, busy: busy
                ) {
                    run { await connection.setTalking(!connection.talkingToMac) }
                }
                .accessibilityIdentifier("audio.talk")
            }
            if let problem = connection.audioProblem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("audio.problem")
            } else if connection.isUsingAudio {
                Label("Por \(connection.audioRoute). Sigue con el iPhone bloqueado.", systemImage: "airpodspro")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("audio.route")
            }
        }
        .disabled(connection.phase != .connected)
        .sensoryFeedback(.selection, trigger: connection.hearingMac)
        .sensoryFeedback(.selection, trigger: connection.talkingToMac)
    }

    private func run(_ work: @escaping () async -> Void) {
        busy = true
        Task {
            await work()
            busy = false
        }
    }
}

private struct AudioToggle: View {
    let title: LocalizedStringKey
    let symbol: String
    let offSymbol: String
    let isOn: Bool
    let busy: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: isOn ? symbol : offSymbol)
                    .symbolEffect(.variableColor.iterative, isActive: isOn && symbol.hasPrefix("speaker"))
                    .frame(width: 22)
                Text(title).fontWeight(.medium)
                Spacer(minLength: 0)
                if busy { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .foregroundStyle(isOn ? Color.white : Color.primary)
            .background(isOn ? Color.accentColor : Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .accessibilityValue(isOn ? L("Activado") : L("Desactivado"))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

// MARK: - Card details

enum ToolSheet: String, Identifiable {
    case disk
    case processes
    case memory
    case battery
    var id: String { rawValue }

    var title: String {
        switch self {
        case .disk: L("Disco")
        case .processes: L("CPU")
        case .memory: L("Memoria")
        case .battery: L("Batería")
        }
    }

    /// What's requested from the Mac, with each section's title (nil for the first).
    var parts: [(tool: MacTool, heading: String?)] {
        switch self {
        case .disk: [(.diskDetails, nil)]
        case .processes: [(.cpu, nil), (.processes, L("Lo que más CPU usa"))]
        case .memory: [(.memory, nil), (.memoryProcesses, L("Lo que más memoria usa"))]
        case .battery: [(.battery, nil)]
        }
    }

    var note: String? {
        switch self {
        case .processes: L("En la lista de procesos, más de 100 % es que usa varios núcleos.")
        case .memory: L("La presión es lo que de verdad indica si falta memoria: que esté casi llena es normal en macOS.")
        case .disk: L("«Libre» incluye lo que macOS puede liberar solo (cachés, copias de iCloud…).")
        default: nil
        }
    }
}

/// What opens when tapping a card: Disk (one section per volume, each with its
/// trash), CPU (processes), Memory (breakdown and apps) or Battery (health, usage, charger).
private struct MacToolSheet: View {
    let connection: MacConnection
    let kind: ToolSheet
    @Environment(\.dismiss) private var dismiss
    @State private var results: [MacTool: ActionResult] = [:]
    @State private var problem: String?
    @State private var loading = false
    /// Trash folders by volume title (the same as the disk section).
    @State private var trashes: [String: Trash] = [:]
    @State private var confirming: Trash?
    @State private var emptying: String?
    @State private var emptied: [String: TrashEmptied] = [:]
    @State private var trashProblems: [String: String] = [:]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let note = kind.note {
                        Text(note)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    content
                }
                .padding(20)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Listo") { dismiss() } }
                ToolbarItem(placement: .topBarLeading) {
                    Button("Actualizar", systemImage: "arrow.clockwise") { Task { await load() } }
                        .disabled(loading)
                        .accessibilityIdentifier("tool.refresh")
                }
            }
            .task { await load() }
            .refreshable { await load() }
            .sensoryFeedback(.success, trigger: emptied.count)
            .confirmationDialog(
                confirming.map { L("¿Vaciar la papelera de \(Self.volumeName($0.title))?") } ?? "",
                isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                titleVisibility: .visible,
                presenting: confirming
            ) { trash in
                Button("Vaciar y liberar \(Self.size(trash.bytes))", role: .destructive) { Task { await empty(trash) } }
            } message: { trash in
                Text("Liberarás \(Self.size(trash.bytes)) en \(Self.volumeName(trash.title)). Lo que hay en esa papelera se borra para siempre.")
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private var content: some View {
        if !results.isEmpty {
            ForEach(kind.parts, id: \.tool) { part in
                if let result = results[part.tool] {
                    if let heading = part.heading {
                        Text(heading)
                            .font(.headline)
                            .padding(.top, 8)
                    }
                    let output = ActionOutput(result.output)
                    if kind == .disk, case .sections(let volumes) = output {
                        volumesView(volumes)
                    } else {
                        FormattedOutput(output: output, succeeded: result.succeeded)
                            .opacity(loading ? 0.5 : 1)
                    }
                }
            }
        } else if let problem {
            Label(problem, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .card()
                .accessibilityIdentifier("tool.problem")
        } else {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40)
        }
    }

    /// Each volume with its data and, below it, its trash.
    private func volumesView(_ volumes: [ActionOutput.Section]) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            ForEach(Array(volumes.enumerated()), id: \.offset) { _, volume in
                VStack(alignment: .leading, spacing: 8) {
                    Label(volume.title, systemImage: "internaldrive")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    KeyValueList(pairs: volume.pairs)
                        .opacity(loading ? 0.5 : 1)
                        .accessibilityIdentifier("result.output")
                    if let trash = trashes[volume.title] {
                        trashRow(trash)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func trashRow(_ trash: Trash) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(role: .destructive) {
                confirming = trash
            } label: {
                HStack {
                    if emptying == trash.title {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: trash.bytes == 0 ? "trash.slash" : "trash")
                    }
                    Text(trash.bytes == 0 ? L("La papelera está vacía") : L("Vaciar la papelera · \(Self.size(trash.bytes))"))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .secondaryButtonStyle()
            .disabled(trash.bytes == 0 || emptying != nil)
            .accessibilityIdentifier("tool.emptyTrash")
            .accessibilityLabel(trash.bytes == 0
                ? L("La papelera de \(Self.volumeName(trash.title)) está vacía")
                : L("Vaciar la papelera de \(Self.volumeName(trash.title)), libera \(Self.size(trash.bytes))"))

            if let done = emptied[trash.title] {
                Label(
                    L("Liberados \(Self.size(done.freed))") + (done.remainingItems > 0
                        ? ". " + (done.remainingItems == 1
                            ? L("\(done.remainingItems) elemento no se pudo borrar (en uso o sin permiso).")
                            : L("\(done.remainingItems) elementos no se pudieron borrar (en uso o sin permiso)."))
                        : ""),
                    systemImage: done.remainingItems > 0 ? "exclamationmark.circle.fill" : "checkmark.circle.fill"
                )
                .font(.subheadline.weight(.medium))
                .foregroundStyle(done.remainingItems > 0 ? .orange : .green)
                .accessibilityIdentifier("tool.trashDone")
            }
            if let message = trashProblems[trash.title] {
                Text(message).font(.footnote).foregroundStyle(.red)
            }
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            var fresh: [MacTool: ActionResult] = [:]
            for part in kind.parts {
                fresh[part.tool] = try await connection.run(part.tool)
            }
            if kind == .disk {
                trashes = Dictionary((try? await connection.trashes())?.map { ($0.title, $0) } ?? [], uniquingKeysWith: { first, _ in first })
            }
            results = fresh
            problem = nil
        } catch {
            if results.isEmpty { problem = error.localizedDescription }
        }
    }

    private func empty(_ trash: Trash) async {
        emptying = trash.title
        trashProblems[trash.title] = nil
        emptied[trash.title] = nil
        defer { emptying = nil }
        do {
            emptied[trash.title] = try await connection.emptyTrash(trash)
            await load()
            await connection.refresh()
        } catch {
            trashProblems[trash.title] = error.localizedDescription
        }
    }

    private static func size(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    /// «Macintosh HD (arranque)» → «Macintosh HD» (strips the "(startup)" suffix). The Mac sends
    /// the suffix in the phone's language, so it's looked up with the same key.
    private static func volumeName(_ title: String) -> String {
        let suffix = L(" (arranque)")
        return title.hasSuffix(suffix) ? String(title.dropLast(suffix.count)) : title
    }
}
