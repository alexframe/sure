# frozen_string_literal: true

require "test_helper"

class OpenfeedAccount::ProcessorTest < ActiveSupport::TestCase
  setup do
    @everyday = openfeed_accounts(:everyday)
    @home_loan = openfeed_accounts(:home_loan)
    @deposit = accounts(:depository)
    @loan = accounts(:loan)
  end

  test "a loan balance is stored as money owed" do
    link(@home_loan, @loan)
    @home_loan.update!(current_balance: -400_000)

    process(@home_loan)

    assert_equal 400_000, @loan.reload.balance
    assert_equal 400_000, @loan.cash_balance
    assert_equal 400_000, @loan.current_anchor_balance
    assert_equal "AUD", @loan.currency
  end

  test "a card balance is stored as money owed" do
    card = accounts(:credit_card)
    link(@everyday, card)
    @everyday.update!(current_balance: -842.15)

    process(@everyday)

    assert_equal BigDecimal("842.15"), card.reload.balance
  end

  test "a deposit balance keeps its sign" do
    link(@everyday, @deposit)
    @everyday.update!(current_balance: -50)

    process(@everyday)

    assert_equal(-50, @deposit.reload.balance)
    assert_equal(-50, @deposit.current_anchor_balance)
  end

  test "a missing balance leaves the account's balance" do
    link(@everyday, @deposit)
    @everyday.update!(current_balance: nil)

    assert_no_changes -> { @deposit.reload.balance } do
      assert_no_difference -> { @deposit.entries.valuations.count } do
        process(@everyday)
      end
    end
  end

  test "imports the stored transactions" do
    link(@everyday, @deposit)
    @everyday.update!(raw_transactions_payload: [
      { transactionId: "t1", amount: "-12.50", transactionDate: "2026-03-09" }
    ])

    assert_difference -> { @deposit.entries.where(source: "openfeed").count }, 1 do
      assert_equal({ transactions_processed: true }, process(@everyday))
    end
  end

  test "a failed transaction keeps the new balance from being explained by the ledger" do
    link(@everyday, @deposit)
    @everyday.update!(raw_transactions_payload: [
      { transactionId: "t1", amount: "-12.50", transactionDate: "2026-03-09" }
    ])
    Account::ProviderImportAdapter.any_instance.stubs(:import_transaction).raises(StandardError, "boom")
    Account.any_instance.expects(:set_current_balance)
      .with(2500, date: Date.current, reuse_explained_anchor: false).once

    process(@everyday)
  end

  test "an account that is not linked is left alone" do
    assert_nil process(@everyday)
  end

  private

    def link(openfeed_account, account)
      AccountProvider.create!(account: account, provider: openfeed_account)
      openfeed_account.reload
    end

    def process(openfeed_account)
      OpenfeedAccount::Processor.new(openfeed_account).process
    end
end
