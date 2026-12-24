# frozen_string_literal: true

module OpenfeedItemsHelper
  # Each account from the openfeed API as a selection row: its name, then its
  # bank and product.
  def openfeed_account_options(accounts)
    accounts.map do |account|
      ProviderItem::AccountSelectionComponent::Option.new(
        id: account["id"],
        name: OpenfeedAccount.name_for(account),
        metadata: account.values_at("providerName", "productName").compact_blank.join(" • ")
      )
    end
  end

  # The history start date each listed account already has, by openfeed id.
  def openfeed_stored_sync_start_dates(item, accounts)
    item.openfeed_accounts.where(account_id: accounts.pluck("id")).pluck(:account_id, :sync_start_date).to_h
  end

  # Each account starts as the type and subtype its category suggests, or as a
  # depository account.
  def openfeed_account_setup_defaults(openfeed_accounts)
    openfeed_accounts.to_h do |openfeed_account|
      [ openfeed_account.id, {
        account_type: openfeed_account.suggested_account_type || "Depository",
        depository_subtype: openfeed_account.suggested_subtype.to_s
      } ]
    end
  end
end
