import AutoMateCore
import SwiftUI

/// Ustawienia: start przy logowaniu, log diagnostyczny, ręczny `config.yaml`.
struct SettingsView: View {
    let model: SettingsModel
    let status: AppStatus
    let ruleCount: Int

    var body: some View {
        Form {
            Section {
                Text("Ustawienia").font(.title2.weight(.semibold))
                Picker("Zakładka", selection: Binding(get: { model.tab }, set: { model.tab = $0 })) {
                    ForEach(SettingsTab.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            switch model.tab {
            case .general: general
            case .permissions: PermissionsView(model: model.permissions)
            case .sync: SyncPane()
            case .ai: AIPane()
            case .about: AboutPane()
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var general: some View {
            Section {
                Toggle("Start przy logowaniu", isOn: Binding(
                    get: { model.isLoginEnabled }, set: { model.setLoginEnabled($0) }))
                    .infoTip(L("Uruchamia autoMate samo po zalogowaniu do macOS, żeby wyzwalacze i reguły plikowe działały bez ręcznego otwierania programu. Włącz, jeśli autoMate ma pracować stale."))
            } footer: {
                Text("Zmiana działa od następnego logowania i nie wyłącza działającej aplikacji.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            LanguageSection(restart: model.permissions.restartAction)
            AppearanceSection()
            PrivacySection()
            Section {
                Toggle("Ikona w pasku menu", isOn: Binding(
                    get: { model.barIconEnabled }, set: { model.setBarIconEnabled($0) }))
                    .infoTip(L("Pokazuje ikonę autoMate w pasku menu u góry ekranu; z niej otwierasz okno, wstrzymujesz wyzwalacze i kończysz program. Wyłącz, jeśli wolisz samą ikonę zastępczą albo launcher."))
                Picker("Ikona zastępcza", selection: Binding(
                    get: { model.chipMode }, set: { model.setChipMode($0) })
                ) {
                    Text("Automatycznie").tag("auto")
                    Text("Zawsze").tag("always")
                    Text("Nigdy").tag("never")
                }
                .infoTip(L("Mała pływająca ikona z tym samym menu co ikona w pasku. Automatycznie: pojawia się tylko wtedy, gdy ikona w pasku jest ukryta; Zawsze: widać ją stale; Nigdy: nie pojawia się."))
                if !model.barIconEnabled, model.chipMode != "always" {
                    Label("Bez ikony w pasku i bez stałej ikony zastępczej autoMate działa niewidocznie: okno otworzysz tylko, uruchamiając aplikację z Findera albo launchera.", systemImage: "eye.slash")
                        .font(.caption).foregroundStyle(.orange)
                }
            } header: {
                Text("Pasek menu")
            } footer: {
                Text("Gdy macOS lub menedżer paska (np. Dimble) ukryje ikonę, autoMate pokazuje małą pływającą ikonę z tym samym menu. Automatycznie: tylko wtedy. Jeśli Dimble pokazuje „Incompatible app”, dodaj tam launcher autoMate i wyłącz tę ikonę: launcher otwiera okno aplikacji.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Diagnostyka") {
                Toggle("Logowanie diagnostyczne", isOn: Binding(
                    get: { model.verbose }, set: { model.setVerbose($0) }))
                    .infoTip(L("Zapisuje do pliku logu szczegóły pracy: zmiany stanu, stan źródeł i każdą wykonaną akcję. Włącz na czas szukania problemu, potem wyłącz; zmiana działa od razu, bez ponownego uruchamiania."))
                LabeledContent("Log") {
                    HStack {
                        Text(model.logPath).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Button("Pokaż log") { model.openLog() }
                    }
                }
            }
            Section("Ręczne reguły") {
                LabeledContent("Reguły w config.yaml", value: "\(ruleCount)")
                LabeledContent("Plik") {
                    HStack {
                        Text(model.configPath).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Button("Otwórz w edytorze") { model.openConfig() }
                    }
                }
                ForEach(status.errorMessages, id: \.self) { message in
                    Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                }
            }
            if let error = model.error {
                Section { Text(error).foregroundStyle(.red) }
            }
    }
}
