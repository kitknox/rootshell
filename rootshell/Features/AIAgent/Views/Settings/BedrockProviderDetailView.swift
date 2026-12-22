#if !CHINA_BUILD
//
//  BedrockProviderDetailView.swift
//  rootshell
//
//  Detail view for configuring the AWS Bedrock provider. Unlike the
//  direct-API providers (which take a single API key), Bedrock binds to
//  an existing AWS Cloud account so the user inherits that account's
//  Access Key or SSO/STS auth automatically.
//

import SwiftUI

struct BedrockProviderDetailView: View {
    private var credentialsManager: AICredentialsManager { AICredentialsManager.shared }

    @ObservedObject private var cloudManager = CloudAccountManager.shared

    @State private var showUnlinkConfirmation = false

    private var awsAccounts: [CloudAccount] {
        cloudManager.accounts(for: AWSProvider.providerID)
    }

    /// The linked AWS account's CloudAccount, if it still exists.
    /// Used both to surface its label in the picker and to detect the
    /// "linked account was deleted elsewhere" case.
    private var linkedAccount: CloudAccount? {
        guard let id = credentialsManager.bedrockCloudAccountID else { return nil }
        return cloudManager.account(for: id)
    }

    var body: some View {
        List {
            accountSection

            if credentialsManager.bedrockCloudAccountID != nil {
                regionSection
                modelsSection
                unlinkSection
            }
        }
        .themedList()
        .navigationTitle("AWS Bedrock")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Unlink AWS Account", isPresented: $showUnlinkConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Unlink", role: .destructive) {
                credentialsManager.bedrockCloudAccountID = nil
            }
        } message: {
            Text("Bedrock will stop using this AWS account. The account itself stays in Cloud settings.")
        }
    }

    // MARK: - Sections

    @ViewBuilder
    private var accountSection: some View {
        Section {
            if awsAccounts.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("No AWS accounts configured")
                        .foregroundStyle(.secondary)
                    Text("Add an AWS account under Settings → Connections → Cloud Providers, then return here to link it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .themedRow()
            } else {
                Picker("Account", selection: Binding<UUID?>(
                    get: { credentialsManager.bedrockCloudAccountID },
                    set: { credentialsManager.bedrockCloudAccountID = $0 }
                )) {
                    Text("None").tag(UUID?.none)
                    ForEach(awsAccounts) { account in
                        Text(accountLabel(account)).tag(UUID?.some(account.id))
                    }
                }
                .themedRow()

                // Surface a warning if the linked account vanished (e.g., user
                // deleted it from Cloud settings while Bedrock was configured).
                if let linkedID = credentialsManager.bedrockCloudAccountID,
                   cloudManager.account(for: linkedID) == nil {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("The linked AWS account no longer exists. Pick another account or unlink Bedrock.")
                            .font(.caption)
                    }
                    .themedRow()
                }
            }
        } header: {
            Text("AWS Account")
        } footer: {
            Text("Bedrock signs API calls with this account's Access Key or SSO/STS credentials.")
        }
    }

    private var regionSection: some View {
        Section {
            Picker("Region", selection: Binding(
                get: { credentialsManager.bedrockRegion },
                set: { credentialsManager.bedrockRegion = $0 }
            )) {
                ForEach(BedrockRegions.regions) { region in
                    Text(BedrockRegions.displayName(for: region.id)).tag(region.id)
                }
            }
            .themedRow()
        } header: {
            Text("Region")
        } footer: {
            Text("Requests are sent to this region. AWS may process them in another region of the same geography, or in any region when a model has no profile for yours.")
        }
    }

    private var modelsSection: some View {
        Section("Available Models") {
            ForEach(AIProviderModel.bedrockModels) { model in
                ModelRow(model: model)
                    .themedRow()
            }
        }
    }

    private var unlinkSection: some View {
        Section {
            Button(role: .destructive) {
                showUnlinkConfirmation = true
            } label: {
                HStack {
                    Spacer()
                    Text("Unlink AWS Account")
                    Spacer()
                }
            }
            .themedRow()
        }
    }

    // MARK: - Actions

    private func accountLabel(_ account: CloudAccount) -> String {
        let methodTag: String
        switch account.authMethod {
        case .awsAccessKey: methodTag = "Access Key"
        case .awsSSO: methodTag = "SSO"
        default: methodTag = ""
        }
        return methodTag.isEmpty ? account.label : "\(account.label) · \(methodTag)"
    }

}

#Preview {
    NavigationStack {
        BedrockProviderDetailView()
    }
}
#endif
