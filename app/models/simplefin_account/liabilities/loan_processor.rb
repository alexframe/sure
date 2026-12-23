# SimpleFin Loan processor for loan-specific features
class SimplefinAccount::Liabilities::LoanProcessor
  # The SimpleFIN protocol has no field for a loan's rate, but lets a server put
  # data it does not define in an account's `extra`. The value is an annual
  # percentage: "6.25" is 6.25%.
  RATE_KEY = "interest-rate"

  def initialize(simplefin_account)
    @simplefin_account = simplefin_account
  end

  def process
    return unless simplefin_account.current_account&.accountable_type == "Loan"

    # Update loan specific attributes if available
    # Balance normalization is handled by SimplefinAccount::Processor.process_account!
    update_rate
  end

  private
    attr_reader :simplefin_account

    def account
      simplefin_account.current_account
    end

    def loan
      account.loan
    end

    # The protocol carries no effective date for the rate, so a change is dated
    # the day a sync first sees it.
    def update_rate
      return if reported_rate.blank?

      loan.with_schedule_lock do
        update = loan.variable_rate_update_for(reported_rate, as_of: account.family.local_date)
        loan.enrich_attributes(update, source: "simplefin") if update
      end

      report_refusal if loan.errors.any?
    end

    def reported_rate
      extra = simplefin_account.extra
      extra[RATE_KEY] if extra.is_a?(Hash)
    end

    def report_refusal
      DebugLogEntry.capture(
        category: "provider_sync",
        level: "warn",
        message: "SimpleFIN loan rate refused by the model",
        source: self.class.name,
        provider_key: "simplefin",
        account: account,
        account_provider: simplefin_account.account_provider,
        metadata: {
          simplefin_account_id: simplefin_account.id,
          errors: loan.errors.full_messages
        }
      )
    end
end
