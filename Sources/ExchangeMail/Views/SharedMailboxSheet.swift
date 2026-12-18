import ExchangeMailKit
import SwiftUI

/// 공유 사서함 추가 시트 (설정 > 계정 > +). 주소를 넣으면 고른 Exchange 계정의 로그인으로 그 사서함을 열어 보고,
/// 열리면 계정 목록과 사이드바에 더해 함께 동기화한다. 처음 한 번은 Microsoft 로그인 창이 공유 사서함 권한을 묻는다.
struct SharedMailboxSheet: View {
    /// 사서함을 더하면 (그 계정 id)
    var added: (String) -> Void = { _ in }
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var ownerID: String?
    @State private var working = false
    @State private var problem: String?

    private var owners: [MailAccount] { model.accounts.sharedOwners }
    private var owner: MailAccount? { owners.first { $0.id == ownerID } ?? owners.first }

    private var isValid: Bool {
        owner != nil && AddressParser.parse(address).valid.count == 1
    }

    var body: some View {
        Form {
            Section {
                TextField(L("공유 사서함 주소"), text: $address, prompt: Text("info@company.com"))  // l10n: data
                    .textContentType(.emailAddress)
                    .onSubmit(add)
                if owners.count > 1 {
                    Picker(L("열 계정"), selection: Binding(get: { owner?.id }, set: { ownerID = $0 })) {
                        ForEach(owners) { Text($0.email).tag(String?.some($0.id)) }
                    }
                } else if let owner {
                    LabeledContent(L("열 계정"), value: owner.email)
                }
            } header: {
                Text(L("공유 사서함 추가"))
            } footer: {
                VStack(alignment: .leading, spacing: Space.sm) {
                    Text(L("Exchange 관리자가 이 계정에 전체 액세스 권한을 준 사서함만 열 수 있습니다. ")
                         + L("처음 추가할 때 Microsoft 로그인 창이 공유 사서함 권한을 한 번 더 묻습니다."))
                        .foregroundStyle(.secondary)
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .fitsContent()
        .frame(width: 460)
        .disabled(working)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(L("취소")) { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(action: add) {
                    if working { ProgressView().controlSize(.small) } else { Text(L("추가")) }
                }
                .disabled(!isValid || working)
            }
        }
        .noInitialFocus()
    }

    private func add() {
        guard isValid, !working, let owner else { return }
        working = true
        problem = nil
        let value = address
        Task {
            defer { working = false }
            do {
                try await model.addSharedMailbox(address: value, ownerID: owner.id)
                if let id = model.accounts.accounts.last?.id { added(id) }
                dismiss()
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}
