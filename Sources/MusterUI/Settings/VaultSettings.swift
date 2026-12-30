import MusterCore
import SwiftUI

/// The saved logins: site and username, and a way to add or remove one. Passwords are never shown.
struct VaultSettings: View {
    enum Part: String, CaseIterable { case logins = "Logins", cards = "Cards", addresses = "Addresses" }
    @State private var part: Part

    init(part: Part = .logins) {
        _part = State(initialValue: part)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Picker("", selection: $part) {
                    ForEach(Part.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                switch part {
                case .logins: LoginsPart()
                case .cards: CardsPart()
                case .addresses: AddressesPart()
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Logins: site and username, never the password.
private struct LoginsPart: View {
    /// Rows are 51 pt; the list grows with them up to five, then scrolls.
    static func listHeight(_ rows: Int) -> CGFloat {
        CGFloat(min(max(rows, 1), 5)) * 51
    }

    @Environment(AppModel.self) private var model
    @State private var site = ""
    @State private var username = ""
    @State private var password = ""
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Logins a teammate can fill, only on their own site and only after you press Run. Passwords stay in your Keychain; no teammate ever reads one.")
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView {
                VStack(spacing: 0) {
                    if model.logins.isEmpty {
                        Text("No logins yet. Add one here, or a teammate will ask in the chat when it needs one.")
                            .font(Theme.rowDetail)
                            .foregroundStyle(Theme.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                    }
                    ForEach(model.logins) { login in
                        LoginRow(login: login) { Removal.login(login, from: model).ask() }
                        if login.id != model.logins.last?.id {
                            Rectangle().fill(Theme.hairline).frame(height: 1).padding(.leading, 52)
                        }
                    }
                }
                .settingsCard()
            }
            .frame(height: Self.listHeight(model.logins.count))

            HStack(spacing: 8) {
                field("Site", text: $site)
                field("Username", text: $username)
                SecureField("Password", text: $password)
                    .textFieldStyle(.plain)
                    .font(Theme.body)
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                Button("Add", action: add)
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(site.isEmpty || username.isEmpty || password.isEmpty)
            }
            Text(problem ?? " ")
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.danger)
                .frame(height: 16, alignment: .leading)
        }
    }

    private func field(_ title: String, text: Binding<String>) -> some View {
        TextField(title, text: text)
            .textFieldStyle(.plain)
            .font(Theme.body)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func add() {
        do {
            try model.saveLogin(site: site, username: username, password: password)
            site = ""
            username = ""
            password = ""
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }
}

private struct LoginRow: View {
    let login: VaultLogin
    let onDelete: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "key")
                .font(Theme.Glyph.vaultKind)
                .foregroundStyle(Theme.secondary)
                .frame(width: 28, height: 28)
                .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(login.site).font(Theme.rowTitle).foregroundStyle(Theme.text)
                Text(login.username).font(Theme.rowDetail).foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 8)
            Button(action: onDelete) {
                Image(systemName: "trash")
                    .font(Theme.Glyph.rowAction)
                    .foregroundStyle(Theme.secondary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .opacity(hovering ? 1 : 0)
            .help("Remove this login and its password")
            .accessibilityLabel("Remove the login for \(login.site)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
    }
}

/// Cards: a name, the last four digits and the sites each may be used on. Never the number.
private struct CardsPart: View {
    @Environment(AppModel.self) private var model
    @State private var name = ""
    @State private var number = ""
    @State private var expiry = ""
    @State private var code = ""
    @State private var sites = ""
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Cards a teammate can type into a payment form, only on the sites you list and only after you press Run. It never pays: that is a separate step you approve.")
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView {
                VStack(spacing: 0) {
                    if model.cards.isEmpty {
                        Text("No cards yet.")
                            .font(Theme.rowDetail)
                            .foregroundStyle(Theme.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                    }
                    ForEach(model.cards) { card in
                        CardRow(card: card) { Removal.card(card, from: model).ask() }
                        if card.id != model.cards.last?.id {
                            Rectangle().fill(Theme.hairline).frame(height: 1).padding(.leading, 52)
                        }
                    }
                }
                .settingsCard()
            }
            .frame(height: LoginsPart.listHeight(model.cards.count))

            HStack(spacing: 8) {
                field("Name", text: $name).frame(width: 120)
                secure("Card number", text: $number)
                field("MM/YY", text: $expiry).frame(width: 70)
                secure("Code", text: $code).frame(width: 60)
            }
            HStack(spacing: 8) {
                field("Sites, like shop.example.com, airline.example", text: $sites)
                Button("Add", action: add)
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(number.isEmpty || expiry.isEmpty || code.isEmpty || sites.isEmpty)
            }
            Text(problem ?? " ")
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.danger)
                .frame(height: 16, alignment: .leading)
        }
    }

    private func field(_ title: String, text: Binding<String>) -> some View {
        TextField(title, text: text)
            .textFieldStyle(.plain)
            .font(Theme.body)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func secure(_ title: String, text: Binding<String>) -> some View {
        SecureField(title, text: text)
            .textFieldStyle(.plain)
            .font(Theme.body)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func add() {
        do {
            let list = sites.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init)
            try model.saveCard(name: name, number: number, expiry: expiry, code: code, sites: list)
            (name, number, expiry, code, sites, problem) = ("", "", "", "", "", nil)
        } catch {
            problem = error.localizedDescription
        }
    }
}

private struct CardRow: View {
    let card: VaultCard
    let onDelete: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "creditcard")
                .font(Theme.Glyph.vaultKind)
                .foregroundStyle(Theme.secondary)
                .frame(width: 28, height: 28)
                .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text("\(card.name) · •••• \(card.last4)").font(Theme.rowTitle).foregroundStyle(Theme.text)
                Text("\(card.expiry) · \(card.sites.joined(separator: ", "))")
                    .font(Theme.rowDetail).foregroundStyle(Theme.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button(action: onDelete) {
                Image(systemName: "trash")
                    .font(Theme.Glyph.rowAction)
                    .foregroundStyle(Theme.secondary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .opacity(hovering ? 1 : 0)
            .help("Remove this card")
            .accessibilityLabel("Remove \(card.name)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
    }
}

/// Addresses: a label and a town in the list; the lines go to the Keychain.
private struct AddressesPart: View {
    @Environment(AppModel.self) private var model
    @State private var label = ""
    @State private var lines = VaultAddress.Lines()
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Addresses a teammate can type into a booking or delivery form, only after you press Run. It never sends the form, and never reads the lines itself.")
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView {
                VStack(spacing: 0) {
                    if model.addresses.isEmpty {
                        Text("No addresses yet.")
                            .font(Theme.rowDetail)
                            .foregroundStyle(Theme.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                    }
                    ForEach(model.addresses) { address in
                        AddressRow(address: address) { Removal.address(address, from: model).ask() }
                        if address.id != model.addresses.last?.id {
                            Rectangle().fill(Theme.hairline).frame(height: 1).padding(.leading, 52)
                        }
                    }
                }
                .settingsCard()
            }
            .frame(height: LoginsPart.listHeight(model.addresses.count))

            HStack(spacing: 8) {
                field("Label, like Home", text: $label).frame(width: 140)
                field("Full name", text: $lines.name)
            }
            field("Street and number", text: $lines.street)
            HStack(spacing: 8) {
                field("Postal code", text: $lines.postalCode).frame(width: 110)
                field("Town", text: $lines.city)
                field("Region", text: $lines.region)
            }
            HStack(spacing: 8) {
                field("Country", text: $lines.country)
                field("Phone", text: $lines.phone)
                Button("Add", action: add)
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(lines.street.isEmpty || lines.city.isEmpty)
            }
            Text(problem ?? " ")
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.danger)
                .frame(height: 16, alignment: .leading)
        }
    }

    private func field(_ title: String, text: Binding<String>) -> some View {
        TextField(title, text: text)
            .textFieldStyle(.plain)
            .font(Theme.body)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func add() {
        do {
            try model.saveAddress(label: label, lines: lines)
            (label, lines, problem) = ("", VaultAddress.Lines(), nil)
        } catch {
            problem = error.localizedDescription
        }
    }
}

private struct AddressRow: View {
    let address: VaultAddress
    let onDelete: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "house")
                .font(Theme.Glyph.vaultKind)
                .foregroundStyle(Theme.secondary)
                .frame(width: 28, height: 28)
                .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(address.label).font(Theme.rowTitle).foregroundStyle(Theme.text)
                Text(address.city).font(Theme.rowDetail).foregroundStyle(Theme.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button(action: onDelete) {
                Image(systemName: "trash")
                    .font(Theme.Glyph.rowAction)
                    .foregroundStyle(Theme.secondary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .opacity(hovering ? 1 : 0)
            .help("Remove this address")
            .accessibilityLabel("Remove \(address.label)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
    }
}
