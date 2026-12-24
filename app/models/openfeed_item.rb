# frozen_string_literal: true

class OpenfeedItem < ProviderItem
  include Encryptable, DestroyableLater

  enum :status, { good: "good", requires_update: "requires_update" }, default: :good

  if encryption_ready?
    encrypts :app_private_key
    encrypts :dpop_private_key
    encrypts :refresh_token
    encrypts :access_token
    encrypts :raw_payload
    encrypts :raw_institution_payload
  end

  validates :name, presence: true

  belongs_to :family
  has_one_attached :logo, dependent: :purge_later

  has_many :openfeed_accounts, dependent: :destroy
  has_many :accounts, through: :openfeed_accounts

  scope :active, -> { where(scheduled_for_deletion: false) }
  scope :syncable, -> { active }
  scope :ordered, -> { order(created_at: :desc) }
  scope :needs_update, -> { where(status: :requires_update) }
  scope :with_credentials, -> { where.not(refresh_token: nil) }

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
