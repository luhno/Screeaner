import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Menu-bar only, even when launched outside an .app bundle (`swift run`).
        NSApp.setActivationPolicy(.accessory)
        AppModel.shared.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Ends the streams and restores a dimmed built-in screen before the process goes.
        AppModel.shared.shutdown()
    }
}

@main
struct ScreeanerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra("Screeaner", systemImage: "rectangle.on.rectangle") {
            MenuView(model: AppModel.shared)
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuView: View {
    @ObservedObject var model: AppModel
    @AppStorage(SettingsKey.hiDPI) private var hiDPI = true
    @AppStorage(SettingsKey.fps) private var fps = 60
    @AppStorage(SettingsKey.bitrateMbps) private var bitrate = 20
    @AppStorage(SettingsKey.codec) private var codec = Codec.h264.rawValue
    @AppStorage(SettingsKey.autoAdb) private var autoAdb = true
    @AppStorage(SettingsKey.adaptiveBitrate) private var adaptiveBitrate = true
    @AppStorage(SettingsKey.udpOverWifi) private var udpOverWifi = true
    @AppStorage(SettingsKey.clipboard) private var clipboard = true
    @AppStorage(SettingsKey.autoOpenApp) private var autoOpenApp = true
    @AppStorage(SettingsKey.mirrorScreen) private var mirrorScreen = ""
    @AppStorage(SettingsKey.favoritesOnly) private var favoritesOnly = true
    @AppStorage(SettingsKey.autoUpdate) private var autoUpdate = true
    @AppStorage(SettingsKey.usb120) private var usb120 = true
    @AppStorage(SettingsKey.usbDirect) private var usbDirect = false
    @AppStorage(SettingsKey.profile) private var profile = StreamProfile.balanced.rawValue
    // Sections remember whether they were open; all start closed (the menu is for quick use).
    @AppStorage("ui.open.video") private var openVideo = false
    @AppStorage("ui.open.connection") private var openConnection = false
    @AppStorage("ui.open.general") private var openGeneral = false
    @AppStorage("ui.open.internet") private var openInternet = false
    @AppStorage("ui.open.paired") private var showPaired = false
    @State private var contentHeight: CGFloat = 0

    /// Taller than this, the middle of the menu scrolls (header and footer stay put).
    private var maxScrollHeight: CGFloat {
        let screen = NSScreen.main?.visibleFrame.height ?? 800
        return max(240, screen - 190)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if let notice = model.notice { noticeBanner(notice) }
            ScrollView(.vertical, showsIndicators: contentHeight > maxScrollHeight) {
                content
                    .background(GeometryReader { geometry in
                        Color.clear.preference(key: ContentHeightKey.self, value: geometry.size.height)
                    })
            }
            .frame(height: min(max(contentHeight, 1), maxScrollHeight))
            .onPreferenceChange(ContentHeightKey.self) { contentHeight = $0 }
            footer
        }
        .padding(14)
        .frame(width: 340)
        .background(Dot.canvas)
        .foregroundStyle(Dot.ink)
        .environment(\.colorScheme, .dark)
        .onAppear { model.menuOpened() }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(model.pairingRequests) { request in
                PairingRequestView(request: request) { decision in
                    model.respond(to: request, decision: decision)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10).fill(Dot.surface))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Dot.signal, lineWidth: 1))
            }
            if model.tablets.isEmpty {
                waiting
            } else {
                ForEach(model.tablets) { tablet in card(tablet) }
            }
            settings
            if !model.hasScreenPermission || !model.hasInputPermission {
                permissions
            }
        }
    }

    private func noticeBanner(_ notice: Notice) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            DotMarker(color: notice.isError ? Dot.signal : Dot.ink)
            Text(notice.text).font(Dot.text(12))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 4)
            Button {
                model.dismissNotice()
            } label: {
                Text("×").font(Dot.text(14, .medium)).foregroundStyle(Dot.inkSecondary)
            }
            .buttonStyle(.plain)
            .help("Fechar")
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Dot.surface))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(notice.isError ? Dot.signal : Dot.line, lineWidth: 1))
    }

    private var header: some View {
        HStack(alignment: .center) {
            Text("SCREEANER")
                .font(Dot.display(18))
                .tracking(0.8)
            Spacer()
            HStack(spacing: 6) {
                DotMarker(color: model.liveCount == 0 ? Dot.inkSecondary : Dot.signal)
                Text(model.liveCount == 0 ? "AGUARDANDO" : (model.liveCount == 1 ? "AO VIVO" : "AO VIVO · \(model.liveCount)"))
                    .font(Dot.mono(10.5))
                    .tracking(1)
                    .foregroundStyle(Dot.inkSecondary)
            }
        }
    }

    private var waiting: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            DotMarker(color: Dot.inkSecondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.status).font(Dot.text(13, .medium))
                Text(usbHint).font(Dot.text(11.5)).foregroundStyle(Dot.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Dot.surface))
    }

    private func card(_ tablet: TabletRow) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if tablet.live { DotMarker(color: Dot.signal) }
                Text(tablet.name).font(Dot.text(14, .semibold))
                Spacer(minLength: 4)
                if let id = tablet.deviceID, let favorite = tablet.favorite {
                    starButton(favorite: favorite) { model.setFavorite(id, !favorite) }
                }
            }
            if !tablet.status.isEmpty && tablet.status != "Transmitindo" {
                Text(tablet.status).font(Dot.text(12)).foregroundStyle(Dot.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !tablet.detail.isEmpty {
                Text(tablet.detail).font(Dot.mono(11)).foregroundStyle(Dot.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !tablet.stats.isEmpty {
                Text(tablet.stats).font(Dot.mono(12)).monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
            if tablet.encoderNormal {
                Rectangle().fill(Dot.line).frame(height: 1)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    DotMarker(color: Dot.signal)
                    Text(tablet.codec == "HEVC"
                         ? "Encoder normal: cerca de 1 quadro a mais de atraso. Teste o H.264."
                         : "Encoder normal: cerca de 1 quadro a mais de atraso. Rode o benchmark no tablet para achar a melhor configuração.")
                        .font(Dot.text(12))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Dot.surface))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Dot.line, lineWidth: 1))
    }

    /// The profile up front (what changes most often); everything else in closed sections
    /// with a one-line summary, so the menu stays short (a menu-bar panel is a glance, not a window).
    private var settings: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 5) {
                DotLabel(text: "Perfil")
                DotSegmented(
                    options: StreamProfile.allCases.map { (label: $0.label, value: $0.rawValue) },
                    selection: $profile
                )
                .help(profileHint)
            }
            VStack(alignment: .leading, spacing: 0) {
                disclosure("Vídeo", summary: videoSummary, isOpen: $openVideo) {
                    compactRow("Resolução") {
                        DotSegmented(options: [(label: "Retina", value: true), (label: "Nativa 1×", value: false)],
                                     selection: $hiDPI, compact: true)
                    }
                    compactRow("Quadros/s") {
                        DotSegmented(options: [30, 60, 90, 120].map { (label: "\($0)", value: $0) },
                                     selection: $fps, mono: true, compact: true)
                    }
                    compactRow("Mbps máx.") {
                        DotSegmented(options: [10, 20, 40, 80].map { (label: "\($0)", value: $0) },
                                     selection: $bitrate, mono: true, compact: true)
                    }
                    compactRow("Codec") {
                        DotSegmented(
                            options: [(label: "H.264", value: Codec.h264.rawValue), (label: "HEVC", value: Codec.hevc.rawValue)],
                            selection: $codec, compact: true
                        )
                    }
                    if model.macScreenNames.count > 1 {
                        compactRow("Espelhar") {
                            Picker("", selection: $mirrorScreen) {
                                Text("Tela principal").tag("")
                                ForEach(model.macScreenNames, id: \.self) { Text($0).tag($0) }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .controlSize(.small)
                        }
                        if !mirrorScreen.isEmpty && !model.macScreenNames.contains(mirrorScreen) {
                            hint("“\(mirrorScreen)” não está conectada: espelhando a tela principal.")
                        }
                    }
                    Text(profile == StreamProfile.balanced.rawValue
                         ? "Valem no perfil Equilibrado; Trabalho e Jogo ajustam alguns por conta própria."
                         : "O perfil \((StreamProfile(rawValue: profile) ?? .balanced).label) ajusta alguns destes por conta própria.")
                        .font(Dot.text(10.5)).foregroundStyle(Dot.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
                disclosure("Conexão", summary: connectionSummary, isOpen: $openConnection) {
                    toggleRow("Bitrate adaptativo", isOn: $adaptiveBitrate)
                    toggleRow("UDP com correção de erros no Wi‑Fi", isOn: $udpOverWifi)
                    toggleRow("120 fps pelo cabo (painéis de 120 Hz)", isOn: $usb120)
                    toggleRow("USB direto, sem depuração (experimental)", isOn: $usbDirect)
                    if !model.usbDirectStatus.isEmpty { hint(model.usbDirectStatus) }
                    toggleRow("USB automático (adb)", isOn: $autoAdb)
                        .disabled(!model.adbAvailable)
                        .opacity(model.adbAvailable ? 1 : 0.45)
                    toggleRow("Abrir o app no tablet ao conectar o USB", isOn: $autoOpenApp)
                        .disabled(!model.adbAvailable || !autoAdb)
                        .opacity(model.adbAvailable && autoAdb ? 1 : 0.45)
                }
                disclosure("Internet", summary: internetSummary, isOpen: $openInternet) {
                    onlineSection
                }
                disclosure("Tablets autorizados", summary: pairedSummary, isOpen: $showPaired) {
                    paired
                }
                disclosure("Geral", summary: generalSummary, isOpen: $openGeneral) {
                    toggleRow("Área de transferência compartilhada", isOn: $clipboard)
                    toggleRow("Abrir o Screeaner ao iniciar o Mac", isOn: Binding(
                        get: { model.launchAtLoginEnabled || model.launchAtLoginNeedsApproval },
                        set: { model.setLaunchAtLogin($0) }
                    ))
                    if model.launchAtLoginNeedsApproval {
                        HStack(spacing: 8) {
                            hint("Falta aprovar em Ajustes › Itens de Início.")
                            Spacer()
                            Button("Abrir") { model.openLoginItemsSettings() }.buttonStyle(DotButtonStyle())
                        }
                    }
                    toggleRow("Atualizar sozinho pelo GitHub", isOn: $autoUpdate)
                }
            }
            .overlay(alignment: .bottom) { Rectangle().fill(Dot.line).frame(height: 1) }
        }
        .onChange(of: hiDPI) { _ in model.restartSessions() }
        .onChange(of: fps) { _ in model.restartSessions() }
        .onChange(of: bitrate) { _ in model.restartSessions() }
        .onChange(of: codec) { _ in model.restartSessions() }
        .onChange(of: adaptiveBitrate) { _ in model.restartSessions() }
        .onChange(of: udpOverWifi) { _ in model.restartSessions() }
        .onChange(of: usb120) { _ in model.restartSessions() }
        .onChange(of: usbDirect) { model.setUsbDirect($0) }
        .onChange(of: profile) { _ in model.restartSessions() }
        .onChange(of: clipboard) { model.clipboardSettingChanged($0) }
        .onChange(of: mirrorScreen) { _ in model.restartSessions(onlyMirror: true) }
        .onChange(of: autoAdb) { model.autoAdbChanged($0) }
        .onChange(of: autoUpdate) { on in if on { model.checkForUpdates() } }
    }

    // MARK: - Section summaries (what a closed section shows)

    private var videoSummary: String {
        "\(hiDPI ? "Retina" : "1×") · \(fps) fps · \(bitrate) Mbps · \(codec == Codec.hevc.rawValue ? "HEVC" : "H.264")"
    }

    private var connectionSummary: String {
        var parts: [String] = []
        if usbDirect { parts.append("USB direto") }
        if autoAdb && model.adbAvailable { parts.append("adb") }
        if udpOverWifi { parts.append("UDP") }
        if usb120 { parts.append("120 fps") }
        return parts.isEmpty ? "padrão" : parts.joined(separator: " · ")
    }

    private var internetSummary: String {
        guard model.online.enabled else { return "desligado" }
        return model.online.reachable ? "ligado" : "ligado · ver"
    }

    private var pairedSummary: String {
        "\(model.pairedTablets.count)" + (favoriteCount > 0 ? " · ★ \(favoriteCount)" : "")
    }

    private var generalSummary: String {
        autoUpdate ? "atualiza sozinho" : "atualização manual"
    }

    /// A section title that opens and closes, with its summary on the right.
    private func disclosure<Content: View>(_ title: String, summary: String, isOpen: Binding<Bool>,
                                           @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { isOpen.wrappedValue.toggle() }
            } label: {
                HStack(spacing: 6) {
                    DotLabel(text: title)
                    Spacer(minLength: 8)
                    Text(summary).font(Dot.mono(10)).foregroundStyle(Dot.inkSecondary)
                        .lineLimit(1).truncationMode(.tail)
                    Text("›").font(Dot.text(13, .medium)).foregroundStyle(Dot.inkSecondary)
                        .rotationEffect(.degrees(isOpen.wrappedValue ? 90 : 0))
                }
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title), \(summary)")
            .accessibilityHint(isOpen.wrappedValue ? "Recolher" : "Expandir")
            if isOpen.wrappedValue {
                VStack(alignment: .leading, spacing: 0) { content() }
                    .padding(.bottom, 8)
            }
        }
        .overlay(alignment: .top) { Rectangle().fill(Dot.line).frame(height: 1) }
    }

    /// Label on the left, control on the right: one line per setting.
    private func compactRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Text(title).font(Dot.text(12)).foregroundStyle(Dot.inkSecondary)
                .frame(width: 70, alignment: .leading)
            content()
        }
        .padding(.vertical, 3)
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(Dot.text(11)).foregroundStyle(Dot.inkSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 3)
    }

    private var updateNeedsAttention: Bool {
        switch model.update {
        case .available, .ready, .failed: return true
        default: return false
        }
    }

    private var updateText: String {
        switch model.update {
        case .idle: return "v\(Proto.appVersion)"
        case .checking: return "v\(Proto.appVersion) · procurando versão nova…"
        case .upToDate: return "v\(Proto.appVersion) · atualizado"
        case .available(let version): return "v\(version) disponível"
        case .downloading(let version): return "Baixando a v\(version)…"
        case .ready(let version):
            return model.liveCount > 0 ? "v\(version) instala ao fim da transmissão" : "v\(version) pronta"
        case .installing(let version): return "Instalando a v\(version)…"
        case .failed(let message): return message
        }
    }

    /// Internet access with no server in between: the switch and what the router said.
    private var onlineSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            toggleRow("Acesso pela internet (sem servidor)", isOn: Binding(
                get: { model.online.enabled },
                set: { model.setOnlineAccess($0) }
            ))
            if model.online.enabled {
                let online = model.online
                if online.checking && online.ipv6.isEmpty && online.publicIPv4 == nil {
                    onlineLine("Verificando o roteador…", ok: nil)
                } else {
                    if let address = online.ipv6.first {
                        onlineLine("IPv6 · \(address)", ok: true)
                        if online.ipv6Opened != true {
                            hint("Se o tablet não conectar de fora, libere no roteador a entrada IPv6 das portas TCP e UDP \(Proto.port) para este Mac.")
                        }
                    } else {
                        onlineLine("IPv6 · sem endereço global (ative o IPv6 no roteador)", ok: false)
                    }
                    if online.cgnat {
                        onlineLine("IPv4 · compartilhado pela operadora (CGNAT): só o IPv6 funciona", ok: false)
                    } else if online.doubleNat {
                        onlineLine("IPv4 · atrás de dois roteadores: ponha o da operadora em modo bridge, ou use o IPv6", ok: false)
                    } else if let ip = online.publicIPv4, let port = online.tcpPort {
                        onlineLine("IPv4 · \(ip):\(port) · porta aberta (\(online.method ?? "roteador"))", ok: true)
                    } else if let ip = online.publicIPv4 {
                        onlineLine("IPv4 · \(ip) · o roteador não abriu a porta: ative o UPnP ou encaminhe TCP e UDP \(Proto.port)", ok: false)
                    } else {
                        onlineLine("IPv4 · o roteador não respondeu (UPnP e NAT-PMP desligados?)", ok: false)
                    }
                }
                if let date = online.lastRemote {
                    onlineLine("Última conexão de fora: \(online.lastRemoteName ?? "tablet"), \(date.formatted(date: .omitted, time: .shortened))", ok: true)
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    hint("Só tablets já pareados entram, com criptografia de ponta a ponta. Conecte uma vez em casa.")
                    Spacer(minLength: 4)
                    Button("Verificar") { model.refreshOnlineAccess() }.buttonStyle(DotButtonStyle())
                }
            }
        }
    }

    private func onlineLine(_ text: String, ok: Bool?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            DotMarker(color: ok == false ? Dot.signal : (ok == true ? Dot.ink : Dot.inkSecondary))
            Text(text).font(Dot.mono(10.5))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    /// ★ / ☆: favorites connect by themselves, without a code.
    private func starButton(favorite: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(favorite ? "★" : "☆")
                .font(.system(size: 17))
                .foregroundStyle(favorite ? Dot.signal : Dot.inkSecondary)
                .frame(width: 28, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(favorite ? "Favorito: conecta sozinho. Clique para desmarcar." : "Marcar como favorito: conecta sozinho, sem código")
        .accessibilityLabel(favorite ? "Desmarcar favorito" : "Marcar como favorito")
    }

    private var favoriteCount: Int { model.pairedTablets.filter(\.favorite).count }

    /// Tablets allowed to connect without a code; removing one makes it pair again.
    /// With a favorite (★) marked, only favorites connect by themselves.
    private var paired: some View {
        VStack(alignment: .leading, spacing: 4) {
            Group {
                if model.pairedTablets.isEmpty {
                    hint("Nenhum ainda. Na primeira conexão, o Mac e o tablet mostram o mesmo código para você confirmar.")
                }
                if !model.pairedTablets.isEmpty {
                    hint(favoriteCount == 0
                         ? "Marque ★ no tablet que deve conectar sozinho, sem código nem aprovação."
                         : (favoritesOnly
                            ? "Os tablets com ★ conectam sozinhos; os outros pedem aprovação no Mac."
                            : "Todos os autorizados conectam sozinhos; ★ só marca os preferidos."))
                    if favoriteCount > 0 {
                        toggleRow("Só favoritos conectam sozinhos", isOn: $favoritesOnly)
                    }
                }
                ForEach(model.pairedTablets) { tablet in
                    HStack(alignment: .center, spacing: 10) {
                        starButton(favorite: tablet.favorite) { model.setFavorite(tablet.id, !tablet.favorite) }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tablet.name).font(Dot.text(12.5, .medium))
                            Text("pareado em \(tablet.pairedAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(Dot.mono(10)).foregroundStyle(Dot.inkSecondary)
                        }
                        Spacer()
                        Button("Remover") { model.revoke(tablet) }.buttonStyle(DotButtonStyle())
                    }
                    .padding(.vertical, 3)
                }
            }
        }
    }

    private func toggleRow(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(title, isOn: isOn)
            .toggleStyle(DotToggleStyle())
            .padding(.vertical, 5)
    }

    private var profileHint: String {
        switch StreamProfile(rawValue: profile) ?? .balanced {
        case .work:
            return "Nitidez primeiro: HEVC, o dobro do bitrate e quadros sem limite de tamanho. Para texto, código e design."
        case .balanced:
            return "Usa os ajustes abaixo como estão."
        case .game:
            return "Latência primeiro: H.264, a taxa máxima do painel e vídeo a 75% da resolução (o tablet amplia). Para jogos e desenho rápido."
        }
    }

    private var usbHint: String {
        if !model.adbAvailable {
            return "adb não encontrado. Para usar USB: brew install android-platform-tools"
        }
        if model.usbDevices > 0 {
            return "USB pronto (\(model.usbDevices) dispositivo\(model.usbDevices > 1 ? "s" : "")). Abra o app no tablet."
        }
        return "Conecte o tablet por USB (depuração USB ativada) ou use o Wi‑Fi."
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 10) {
            DotLabel(text: "Permissões")
            if !model.hasScreenPermission {
                permissionRow("Gravação de Tela", "Para capturar o display virtual.") {
                    open("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
                }
            }
            if !model.hasInputPermission {
                permissionRow("Acessibilidade", "Para o toque do tablet controlar o Mac.") {
                    InputInjector.requestPermission()
                }
            }
        }
    }

    private func permissionRow(_ title: String, _ detail: String, action: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 10) {
            DotMarker(color: Dot.signal)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Dot.text(13, .medium))
                Text(detail).font(Dot.text(11.5)).foregroundStyle(Dot.inkSecondary)
            }
            Spacer()
            Button("Permitir", action: action).buttonStyle(DotButtonStyle(primary: true))
        }
    }

    /// Version and updates on one line, addresses and Sair on the other.
    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 6) {
                DotMarker(color: updateNeedsAttention ? Dot.signal : Dot.inkSecondary, size: 5)
                Text(updateText).font(Dot.mono(10)).foregroundStyle(Dot.inkSecondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Spacer(minLength: 4)
                switch model.update {
                case .available:
                    Button("Instalar") { model.installUpdate() }.buttonStyle(DotButtonStyle(primary: true))
                case .ready:
                    Button("Instalar agora") { model.installUpdate() }.buttonStyle(DotButtonStyle(primary: true))
                case .checking, .downloading, .installing:
                    EmptyView()
                default:
                    Button("Verificar") { model.checkForUpdates() }.buttonStyle(DotButtonStyle())
                }
            }
            HStack(alignment: .center, spacing: 6) {
                let addresses = model.ipAddresses
                Text((addresses.isEmpty ? "sem rede" : addresses.joined(separator: " · "))
                     + (TabletApk.bundled.map { " · tablet v\($0.versionName)" } ?? ""))
                    .font(Dot.mono(10)).foregroundStyle(Dot.inkSecondary)
                    .lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer(minLength: 4)
                Button("Sair") { NSApp.terminate(nil) }.buttonStyle(DotButtonStyle())
            }
        }
    }

    private func open(_ string: String) {
        if let url = URL(string: string) { NSWorkspace.shared.open(url) }
    }
}

/// Height of the menu's scrolling middle, measured so the window hugs short content.
private struct ContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
