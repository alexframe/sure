class Provider::OpenfeedAdapter < Provider::Base
  include Provider::Syncable
  include Provider::InstitutionMetadata

  Provider::Factory.register("OpenfeedAccount", self)
  declares_connection key: "openfeed", name: "openfeed", panel: { shape: :single },
                      metadata: { region: "AU", kinds: %w[Bank], maturity: :alpha, logo_text: "OF", domain: "openfeed.au" },
                      lists: { settings_page: ->(items) { items.active.ordered.select(:id) } }

  def self.supported_account_types
    %w[Depository CreditCard Loan]
  end

  # One entry for the family, or one per signed-in connection when there are
  # several, so the user chooses which connection's accounts to link.
  def self.connection_configs(family:)
    return [] unless family.can_connect_openfeed?

    openfeed_items = family.openfeed_items.syncable.ordered
    return [ connection_config_for(nil) ] unless openfeed_items.many?

    openfeed_items.map { |openfeed_item| connection_config_for(openfeed_item) }
  end

  def self.connection_config_for(openfeed_item)
    path_params = { openfeed_item_id: openfeed_item&.id }.compact

    {
      key: [ "openfeed", openfeed_item&.id ].compact.join("_"),
      name: openfeed_item ? I18n.t("openfeed_items.provider_connection.name", name: openfeed_item.name) : I18n.t("openfeed_items.provider_connection.default_name"),
      description: openfeed_item ? I18n.t("openfeed_items.provider_connection.description", name: openfeed_item.name) : I18n.t("openfeed_items.provider_connection.default_description"),
      can_connect: true,
      new_account_path: ->(accountable_type, return_to) {
        Rails.application.routes.url_helpers.select_accounts_openfeed_items_path(
          accountable_type: accountable_type, return_to: return_to, **path_params
        )
      },
      existing_account_path: ->(account_id) {
        Rails.application.routes.url_helpers.select_existing_account_openfeed_items_path(account_id: account_id, **path_params)
      }
    }
  end
  private_class_method :connection_config_for

  def self.build_provider(family: nil)
    return nil unless family.present?

    family.openfeed_items.active.with_credentials.ordered.first&.openfeed_provider
  end

  def provider_name
    "openfeed"
  end

  def sync_path
    Rails.application.routes.url_helpers.sync_openfeed_item_path(item)
  end

  def item
    provider_account.openfeed_item
  end

  def institution_name
    provider_account.institution_metadata&.dig("name")
  end
end
