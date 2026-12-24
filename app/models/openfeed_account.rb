# frozen_string_literal: true

class OpenfeedAccount < ProviderAccount
  include CurrencyNormalizable, Encryptable
  include OpenfeedAccount::DataHelpers

  # openfeed's product categories. Any other category is offered as every supported type.
  ACCOUNTABLE_TYPES = {
    "TRANS_AND_SAVINGS_ACCOUNTS" => "Depository",
    "TRAVEL_CARDS" => "Depository",
    "REGULATED_TRUST_ACCOUNTS" => "Depository",
    "TERM_DEPOSITS" => "Depository",
    "CRED_AND_CHRG_CARDS" => "CreditCard",
    "RESIDENTIAL_MORTGAGES" => "Loan",
    "BUSINESS_LOANS" => "Loan",
    "OVERDRAFTS" => "Loan",
    "PERS_LOANS" => "Loan",
    "MARGIN_LOANS" => "Loan",
    "LEASES" => "Loan",
    "TRADE_FINANCE" => "Loan"
  }.freeze

  DEFAULT_SUBTYPES = {
    "TERM_DEPOSITS" => "cd",
    "CRED_AND_CHRG_CARDS" => "credit_card",
    "RESIDENTIAL_MORTGAGES" => "mortgage",
    "BUSINESS_LOANS" => "business",
    "OVERDRAFTS" => "line_of_credit",
    "PERS_LOANS" => "other",
    "MARGIN_LOANS" => "other",
    "LEASES" => "other",
    "TRADE_FINANCE" => "other"
  }.freeze

  if encryption_ready?
    encrypts :raw_payload
    encrypts :raw_transactions_payload
    encrypts :raw_account_details_payload
  end

  belongs_to :openfeed_item

  has_one :linked_account, through: :account_provider, source: :account

  validates :name, :currency, :account_id, presence: true
  validates :account_id, uniqueness: { scope: :openfeed_item_id }
  validates :sync_start_date, comparison: { less_than_or_equal_to: -> { Date.current } }, allow_nil: true,
    if: :will_save_change_to_sync_start_date?
  validate :reject_unparseable_sync_start_date, if: :will_save_change_to_sync_start_date?

  scope :with_linked, -> { joins(:account_provider) }
  scope :without_linked, -> { where.missing(:account_provider) }
  scope :needs_setup, -> { without_linked.where(ignored: false) }
  scope :ordered, -> { order(created_at: :desc) }

  def self.name_for(account_data)
    account_data.with_indifferent_access[:displayName]
  end

  # Only a fallback: linking uses the currency of the stored account.
  def self.currency_for(account_data)
    account_data.with_indifferent_access[:currency].presence || "AUD"
  end

  def self.accountable_type_for(account_data)
    ACCOUNTABLE_TYPES[account_data.with_indifferent_access[:productCategory]]
  end

  def self.default_accountable_attributes(_accountable_type)
    {}
  end

  def suggested_account_type
    ACCOUNTABLE_TYPES[account_type]
  end

  def suggested_subtype
    DEFAULT_SUBTYPES[account_type]
  end

  # openfeed does not document the sign of a liability, which Sure stores as a positive amount owed
  def balance_for(accountable_type)
    accountable_type.in?(%w[CreditCard Loan]) ? super.abs : super
  end

  # An account of the type its category suggests takes that category's subtype,
  # unless setup chose one.
  def new_account_attributes(accountable_type, attributes)
    subtype = suggested_subtype if accountable_type == suggested_account_type
    return attributes if subtype.nil? || attributes[:accountable_attributes].present?

    attributes.merge(accountable_attributes: { subtype: subtype })
  end

  # openfeed reports the currency with the balance, not with the account.
  def upsert_from_openfeed!(account_data)
    data = account_data.with_indifferent_access

    update!(
      account_id: data[:accountId],
      name: self.class.name_for(data),
      currency: currency.presence || self.class.currency_for(data),
      account_status: data[:status],
      account_type: data[:productCategory],
      provider: data[:providerName],
      institution_metadata: { name: data[:providerName] }.compact,
      raw_payload: account_data
    )
  end

  def upsert_balance!(balance_data)
    data = balance_data.with_indifferent_access

    update!({
      current_balance: parse_decimal(data[:currentBalance]),
      available_balance: parse_decimal(data[:availableBalance]),
      currency: parse_currency(data[:currency])
    }.compact)
  end

  def upsert_openfeed_transactions_snapshot!(rows)
    update!(raw_transactions_payload: rows)
  end

  def upsert_account_details!(detail, fetched_at:)
    update!(raw_account_details_payload: detail, account_details_fetched_at: fetched_at)
  end

  private

    # Rails reads an unparseable date as nil, which would otherwise pass for a cleared field
    def reject_unparseable_sync_start_date
      return unless sync_start_date.nil? && sync_start_date_before_type_cast.present?

      errors.add(:sync_start_date, :invalid)
    end
end
