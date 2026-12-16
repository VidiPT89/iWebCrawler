import SwiftUI

struct DiscoveriesView: View {
    @ObservedObject var model: CrawlerModel
    @EnvironmentObject private var prefs: Preferences
    @Environment(\.colorScheme) private var scheme
    @Environment(\.verticalSizeClass) private var height
    var body: some View {
        Group {
            if height == .compact {
                // An iPhone on its side: the list keeps the whole height and the controls move next to it.
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        if !model.discoveries.isEmpty { filters }
                        content
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Divider()
                    ScrollView {
                        VStack(spacing: 0) {
                            if !model.discoveries.isEmpty { searchField.padding(.top, 12) }
                            footer
                        }
                    }.frame(width: 270)
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    title
                    if !model.discoveries.isEmpty { searchField; filters }
                    content
                    Divider()
                    footer
                }
            }
        }
        .background(Brand.surface(scheme))
        // Larger text would leave no room for the list itself.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
    private var title: some View {
        HStack {
            Text(prefs.text("Descobertas", "Discoveries")).font(.system(.title3, design: .rounded, weight: .semibold))
            Spacer()
            Text(String(model.discoveries.count)).font(.caption.monospacedDigit()).foregroundStyle(Brand.accent(scheme)).padding(7).background(Brand.amber.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
        }.padding(20)
    }
    private var searchField: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prefs.text("Filtrar descobertas…", "Filter discoveries…"), text: $model.search).textFieldStyle(.plain)
        }.padding(10).background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8)).padding(.horizontal, 20)
    }
    private var filters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(model.availableFilters, id: \.self) { type in
                    Button { model.filter = type } label: {
                        Text(type == "All" ? prefs.text("Tudo", "All") : type == "Broken" ? prefs.text("Partidas", "Broken") : prefs.typeName(type)).font(.system(size: 10, weight: .medium, design: .monospaced))
                            .padding(.horizontal, 8).padding(.vertical, 7)
                            .background(model.filter == type ? Brand.amber.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 6))
                            .foregroundStyle(model.filter == type ? Brand.accent(scheme) : .secondary)
                    }.buttonStyle(.plain).accessibilityAddTraits(model.filter == type ? .isSelected : [])
                }
            }
        }.padding(.horizontal, 20).padding(.vertical, 12)
    }
    private var footer: some View {
        VStack(spacing: 8) {
            // Full names when there is room, short ones in a narrow panel, stacked only for very large text.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { footerActions(short: false) }
                HStack(spacing: 6) { footerActions(short: true) }.controlSize(.small)
                VStack(spacing: 8) { footerActions(short: true) }
            }.labelStyle(.titleAndIcon).lineLimit(1)
            if !model.exportFiles.isEmpty { formats }
            if model.citing || !model.citable.isEmpty {
                Text(prefs.text("Os dados das referências vêm do doi.org, do PubMed e da Wikipédia. Só é enviado o identificador.", "Reference details come from doi.org, PubMed and Wikipedia. Only the identifier is sent.")).font(.system(size: 9)).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            Text(model.isDemo ? prefs.text("A demonstração não é guardada no histórico.", "The demonstration is not saved to your history.") : prefs.text("Guardada no histórico deste dispositivo.", "Saved to this device’s history.")).font(.system(size: 9)).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity).padding(16)
    }
    @ViewBuilder private var content: some View {
        if model.discoveries.isEmpty {
            Spacer()
            VStack(alignment: .leading, spacing: 14) {
                Image(systemName: "point.3.connected.trianglepath.dotted").font(.system(size: 32, weight: .ultraLight)).foregroundStyle(Brand.accent(scheme))
                Text(prefs.text("Os caminhos\naparecem aqui.", "The paths\nappear here.")).font(.system(.title2, design: .serif))
                Text(prefs.text("Inicia uma exploração. Cada ligação encontrada passa a fazer parte da tua coleção.", "Start exploring. Every link you find becomes part of your collection.")).font(.subheadline).foregroundStyle(.secondary).lineSpacing(4)
            }.padding(24)
            Spacer()
        } else if model.filtered.isEmpty {
            ContentUnavailableView(prefs.text("Sem resultados", "No results"), systemImage: "magnifyingglass", description: Text(prefs.text("Nenhuma descoberta corresponde a “\(model.search)”.", "No discoveries match “\(model.search)”.")))
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.filtered.reversed()) { item in
                        Button { model.selectedDiscovery = item } label: {
                        VStack(alignment: .leading, spacing: 7) {
                            HStack {
                                Text(prefs.typeName(item.type).uppercased()).font(.system(size: 9, weight: .semibold, design: .monospaced)).tracking(1).foregroundStyle(Brand.accent(scheme))
                                Spacer()
                                HealthBadge(health: item.health, status: item.status)
                                Image(systemName: "arrow.up.right").font(.system(size: 10)).foregroundStyle(.tertiary)
                            }
                            Text(item.citation?.title ?? item.title).font(.system(size: 13, weight: .medium)).lineLimit(2)
                            if let summary = item.citation?.summary, !summary.isEmpty { Text(summary).font(.system(size: 11, design: .serif)).foregroundStyle(.secondary).lineLimit(1) }
                            Text(item.host).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
                        }.padding(.vertical, 15).padding(.horizontal, 20)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Brand.surface(scheme))
                        }.buttonStyle(.plain)
                            .contextMenu {
                                ShareLink(prefs.text("Partilhar ligação", "Share link"), item: item.url)
                                Button(prefs.text("Explorar este endereço", "Explore this address")) { model.explore(item.url) }
                            }
                        Divider().padding(.horizontal, 20)
                    }
                }
            }
        }
    }

    private var formats: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { formatLinks(CollectionExport.Format.allCases) }
            VStack(spacing: 6) {
                HStack(spacing: 6) { formatLinks([.json, .csv]) }
                HStack(spacing: 6) { formatLinks([.bib, .ris]) }
            }
        }.buttonStyle(.borderedProminent).tint(Brand.amber)
    }
    private func formatLinks(_ formats: [CollectionExport.Format]) -> some View {
        ForEach(formats) { format in
            if let file = model.exportFiles[format] {
                ShareLink(item: file) { Text(format.title).font(.caption.weight(.semibold)).lineLimit(1).fixedSize() }.accessibilityIdentifier("export.\(format.rawValue)")
            }
        }
    }
    @ViewBuilder private func footerActions(short: Bool) -> some View {
        if !model.discoveries.isEmpty {
            Button { model.checkLinks() } label: {
                Label(model.checking ? (short ? "\(model.checkedCount) / \(model.checkTotal)" : prefs.text("A verificar \(model.checkedCount) / \(model.checkTotal) · Parar", "Checking \(model.checkedCount) / \(model.checkTotal) · Stop")) : short ? prefs.text("Verificar", "Check") : prefs.text("Verificar ligações", "Check links"), systemImage: model.checking ? "stop.circle" : "checkmark.shield")
            }.buttonStyle(.bordered).disabled(!model.checking && model.checkable.isEmpty).accessibilityLabel(model.checking ? prefs.text("Parar a verificação", "Stop checking") : prefs.text("Verificar ligações", "Check links")).accessibilityIdentifier("links.check")
        }
        if model.citing || !model.citable.isEmpty {
            Button { model.fetchCitations() } label: {
                Label(model.citing ? (short ? "\(model.citedCount) / \(model.citeTotal)" : prefs.text("A procurar \(model.citedCount) / \(model.citeTotal) · Parar", "Looking up \(model.citedCount) / \(model.citeTotal) · Stop")) : short ? prefs.text("Completar", "Complete") : prefs.text("Completar referências", "Complete references"), systemImage: model.citing ? "stop.circle" : "text.book.closed")
            }.buttonStyle(.bordered).accessibilityLabel(model.citing ? prefs.text("Parar a procura", "Stop looking up") : prefs.text("Completar referências", "Complete references")).accessibilityIdentifier("references.complete")
        }
        if model.exportFiles.isEmpty {
            Button { model.pause(); model.prepareExport() } label: {
                Label(short ? prefs.text("Exportar", "Export") + (model.isFiltered ? " (\(model.filtered.count))" : "") : model.isFiltered ? prefs.text("Exportar seleção (\(model.filtered.count))", "Export selection (\(model.filtered.count))") : prefs.text("Exportar coleção", "Export collection"), systemImage: "square.and.arrow.up")
            }.buttonStyle(.bordered).disabled(model.filtered.isEmpty).accessibilityLabel(model.isFiltered ? prefs.text("Exportar seleção (\(model.filtered.count))", "Export selection (\(model.filtered.count))") : prefs.text("Exportar coleção", "Export collection")).accessibilityIdentifier("export.prepare")
        }
    }
}

struct DiscoveryDetail: View {
    let item: Discovery
    @ObservedObject var model: CrawlerModel
    @EnvironmentObject private var prefs: Preferences
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(prefs.typeName(item.type).uppercased()).font(.caption.monospaced()).foregroundStyle(Brand.amber)
                    Text(item.citation?.title ?? item.title).font(.system(.title2, design: .serif))
                    if let citation = item.citation {
                        VStack(alignment: .leading, spacing: 4) {
                            if !citation.authors.isEmpty { Text(authors(citation)).font(.callout) }
                            Text(source(citation)).font(.callout).foregroundStyle(.secondary)
                        }.textSelection(.enabled)
                    }
                    if let identifier = item.identifier { Text("\(prefs.typeName(item.type)) \(identifier)").font(.callout.monospaced()).textSelection(.enabled) }
                    Text(item.url).font(.callout.monospaced()).textSelection(.enabled)
                    if item.health != .unchecked { HealthBadge(health: item.health, status: item.status, detailed: true) }
                    Divider()
                    Text(prefs.text("Encontrado em", "Found on")).font(.caption).foregroundStyle(.secondary)
                    ForEach(item.pages, id: \.self) { page in Text(page).font(.caption.monospaced()).textSelection(.enabled) }
                    ViewThatFits(in: .horizontal) {
                        HStack { actions }
                        VStack(alignment: .leading, spacing: 12) { actions }
                    }.lineLimit(1)
                }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle(prefs.text("Ligação", "Link"))
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(prefs.text("Fechar", "Close")) { model.selectedDiscovery = nil } } }
        }
        .tint(Brand.accent(scheme))
        #if os(macOS)
        .frame(width: 560, height: 480)
        #endif
    }
    @ViewBuilder private var actions: some View {
        Button(prefs.text("Explorar endereço", "Explore address")) { model.explore(item.url) }.buttonStyle(ActionButtonStyle())
        ShareLink(prefs.text("Partilhar", "Share"), item: item.url).buttonStyle(.bordered)
        if item.citation != nil { ShareLink("BibTeX", item: CollectionExport.bibTeX([item])).buttonStyle(.bordered) }
    }
    private func authors(_ citation: Citation) -> String {
        let shown = citation.authors.prefix(8).map(\.natural).joined(separator: ", ")
        return citation.authors.count > 8 ? shown + " et al." : shown
    }
    private func source(_ citation: Citation) -> String {
        let volume = citation.volume.map { $0 + (citation.issue.map { "(\($0))" } ?? "") }
        return [citation.container, volume, citation.pages, citation.container == nil ? citation.publisher : nil, citation.year.map(String.init)].compactMap { $0 }.joined(separator: " · ")
    }
}

struct HealthBadge: View {
    let health: LinkHealth
    let status: Int?
    var detailed = false
    @EnvironmentObject private var prefs: Preferences
    var body: some View {
        if health != .unchecked {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(detailed ? description : short).font(.system(size: detailed ? 11 : 9, weight: .medium, design: .monospaced))
            }.foregroundStyle(health.isProblem ? Brand.broken : .secondary)
            .accessibilityElement(children: .combine)
        }
    }
    private var color: Color {
        switch health { case .ok: .green; case .redirected, .restricted: Brand.amber; case .broken, .unreachable: Brand.broken; case .skipped, .unchecked: .gray }
    }
    private var short: String {
        switch health { case .unreachable: prefs.text("SEM RESPOSTA", "NO RESPONSE"); case .skipped: "HTTP"; default: status.map(String.init) ?? "" }
    }
    private var description: String {
        switch health {
        case .ok: prefs.text("Disponível", "Available") + " · \(status ?? 0)"
        case .redirected: prefs.text("Redireciona", "Redirects") + " · \(status ?? 0)"
        case .restricted: prefs.text("Acesso restrito a verificações automáticas", "Restricted for automated checks") + " · \(status ?? 0)"
        case .broken: prefs.text("Partida", "Broken") + " · \(status ?? 0)"
        case .unreachable: prefs.text("Sem resposta do servidor", "No response from the server")
        case .skipped: prefs.text("Não verificada: ligação HTTP sem encriptação", "Not checked: unencrypted HTTP link")
        case .unchecked: ""
        }
    }
}
