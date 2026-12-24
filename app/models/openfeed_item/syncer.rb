# frozen_string_literal: true

class OpenfeedItem::Syncer < ProviderItem::Syncer
  private

    def credentials_error?(error)
      error.is_a?(Provider::Openfeed::AuthenticationError)
    end

    def user_safe_error_message(error)
      return super unless error.is_a?(Provider::Openfeed::CreditsExhaustedError)

      I18n.t("openfeed_items.syncer.credits_exhausted")
    end

    def import_arguments(sync, synced_at:)
      { sync: sync, fetched_at: synced_at }
    end

    def process_arguments(synced_at:)
      { as_of: provider_item.family.local_date(synced_at) }
    end

    def awaiting_setup_accounts
      provider_item.openfeed_accounts.needs_setup
    end
end
