# frozen_string_literal: true

class OpenfeedItem < ProviderItem
  include Provided, Encryptable, DestroyableLater

  TOKEN_REFRESH_BUFFER = 60.seconds

  enum :status, { good: "good", requires_update: "requires_update" }, default: :good

  if encryption_ready?
    encrypts :app_private_key
    encrypts :dpop_private_key
    encrypts :refresh_token
    encrypts :access_token
    encrypts :raw_payload
    encrypts :raw_institution_payload
  end

  before_validation :generate_keys, on: :create

  validates :name, presence: true

  belongs_to :family
  has_one_attached :logo, dependent: :purge_later

  has_many :openfeed_accounts, dependent: :destroy
  has_many :accounts, through: :openfeed_accounts

  scope :active, -> { where(scheduled_for_deletion: false) }
  scope :syncable, -> { active.with_credentials.where.not(grant_id: [ nil, "" ]) }
  scope :ordered, -> { order(created_at: :desc) }
  scope :needs_update, -> { where(status: :requires_update) }
  scope :with_credentials, -> { where.not(refresh_token: nil) }

  def registered?
    app_id.present? && client_id.present?
  end

  def connected?
    refresh_token.present? && grant_id.present?
  end

  def credentials_configured?
    connected?
  end

  def credentials_update_required?
    requires_update?
  end

  def public_jwks
    JSON.pretty_generate(Provider::Openfeed::Keys.jwks(app_private_key))
  end

  def store_tokens!(tokens)
    update!(
      access_token: tokens.access_token,
      access_token_expires_at: tokens.expires_in.seconds.from_now,
      refresh_token: tokens.refresh_token,
      grant_id: tokens.grant_id || grant_id,
      status: :good
    )
  end

  # The lock reloads the row, so a refresh token another process has already spent is never sent again
  def fresh_access_token(rejected: nil)
    refusal = nil

    with_lock do
      store_tokens!(openfeed_auth.refresh(refresh_token)) if access_token_stale?(rejected)
    rescue Provider::Openfeed::AuthenticationError => e
      # Raised after the transaction, which would otherwise roll the status back
      refusal = e
      update!(status: :requires_update)
    end

    raise refusal if refusal

    access_token
  end

  # `fetched_at` is the sync's own clock, which also dates what processing finds
  def import_latest_openfeed_data(sync: nil, fetched_at: Time.current)
    provider = openfeed_provider
    raise StandardError, I18n.t("openfeed_items.errors.provider_not_configured") unless provider

    OpenfeedItem::Importer.new(self, openfeed_provider: provider, sync: sync, fetched_at: fetched_at).import
  rescue => e
    capture_failure("openfeed import failed", e, openfeed_item_id: id)
    raise
  end

  def process_accounts(as_of: Date.current)
    linked_openfeed_accounts.includes(account_provider: :account).map do |openfeed_account|
      result = OpenfeedAccount::Processor.new(openfeed_account, as_of: as_of).process
      { openfeed_account_id: openfeed_account.id, success: true, result: result }
    rescue => e
      capture_failure("Failed to process openfeed account", e,
                      account_provider: openfeed_account.account_provider, openfeed_account_id: openfeed_account.id)
      { openfeed_account_id: openfeed_account.id, success: false, error: e.message }
    end
  end

  def schedule_account_syncs(parent_sync: nil, window_start_date: nil, window_end_date: nil)
    accounts.visible.map do |account|
      account.sync_later(
        parent_sync: parent_sync,
        window_start_date: window_start_date,
        window_end_date: window_end_date
      )
      { account_id: account.id, success: true }
    rescue => e
      capture_failure("openfeed account sync scheduling failed", e, openfeed_item_id: id, account_id: account.id)
      { account_id: account.id, success: false, error: e.message }
    end
  end

  def linked_openfeed_accounts
    openfeed_accounts.joins(:account_provider)
  end

  def sync_status_summary
    if account_counts[:total] == 0
      I18n.t("openfeed_items.sync_status.no_accounts")
    elsif account_counts[:needs_setup] == 0
      I18n.t("openfeed_items.sync_status.synced", count: account_counts[:linked])
    else
      I18n.t("openfeed_items.sync_status.synced_with_setup", linked: account_counts[:linked], unlinked: account_counts[:needs_setup])
    end
  end

  def connected_institutions
    openfeed_accounts.where.not(institution_metadata: nil).pluck(:institution_metadata).uniq
  end

  def institution_summary
    institutions = connected_institutions
    return I18n.t("openfeed_items.institution_summary.none") if institutions.empty?

    I18n.t("openfeed_items.institution_summary.count", count: institutions.count)
  end

  def linked_accounts_count
    account_counts[:linked]
  end

  def unlinked_accounts_count
    account_counts[:needs_setup]
  end

  def total_accounts_count
    account_counts[:total]
  end

  private

    def generate_keys
      self.app_private_key = Provider::Openfeed::Keys.generate if app_private_key.blank?
      self.dpop_private_key = Provider::Openfeed::Keys.generate if dpop_private_key.blank?
    end

    def access_token_stale?(rejected)
      access_token.blank? ||
        access_token_expires_at.nil? ||
        access_token_expires_at <= TOKEN_REFRESH_BUFFER.from_now ||
        access_token == rejected
    end

    def capture_failure(message, error, account_provider: nil, **metadata)
      DebugLogEntry.capture(
        category: "provider_sync",
        level: "error",
        message: message,
        source: self.class.name,
        provider_key: "openfeed",
        family: family,
        account_provider: account_provider,
        metadata: { **metadata, error_class: error.class.name, error: error.message }
      )
    end

    # One grouped query instead of a COUNT for each figure.
    def account_counts
      @account_counts ||= begin
        rows = openfeed_accounts
          .left_joins(:account_provider)
          .group(:ignored, Arel.sql("account_providers.id IS NULL"))
          .count

        {
          total: rows.values.sum,
          linked: rows.sum { |(_ignored, unlinked), count| unlinked ? 0 : count },
          needs_setup: rows.sum { |(ignored, unlinked), count| unlinked && !ignored ? count : 0 }
        }
      end
    end
end
