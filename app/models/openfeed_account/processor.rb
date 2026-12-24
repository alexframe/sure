# frozen_string_literal: true

class OpenfeedAccount::Processor
  attr_reader :openfeed_account, :as_of

  def initialize(openfeed_account, as_of: Date.current)
    @openfeed_account = openfeed_account
    @as_of = as_of
  end

  def process
    account = openfeed_account.current_account
    return unless account

    # Read before the import, which can cross midnight
    date = Date.current
    balance = update_account_balance(account)

    transactions = OpenfeedAccount::Transactions::Processor.new(openfeed_account).process

    # After the import, because the anchor is judged against the imported entries
    account.set_current_balance(balance, date: date, reuse_explained_anchor: transactions[:success]) if balance

    OpenfeedAccount::LoanDetailsProcessor.new(openfeed_account, as_of: as_of).process

    account.broadcast_sync_complete

    { transactions_processed: transactions[:total].positive? }
  end

  private

    # Returns nil, leaving the account's balance alone, until openfeed has reported one
    def update_account_balance(account)
      return if openfeed_account.current_balance.nil?

      balance = openfeed_account.balance_for(account.accountable_type)
      account.update!(balance: balance, cash_balance: balance, currency: openfeed_account.currency)
      balance
    end
end
