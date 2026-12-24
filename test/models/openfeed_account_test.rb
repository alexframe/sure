# frozen_string_literal: true

require "test_helper"

class OpenfeedAccountTest < ActiveSupport::TestCase
  setup do
    @openfeed_account = openfeed_accounts(:everyday)
  end

  test "maps each product category to an account type" do
    {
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
    }.each do |category, accountable_type|
      assert_equal accountable_type, OpenfeedAccount.accountable_type_for("productCategory" => category), category
    end

    assert_nil OpenfeedAccount.accountable_type_for("productCategory" => "SOMETHING_NEW")
    assert_nil OpenfeedAccount.accountable_type_for({})
  end

  test "a new loan account starts with the matching subtype" do
    assert_equal({ subtype: "mortgage" }, accountable_attributes_for("RESIDENTIAL_MORTGAGES", "Loan"))
    assert_equal({ subtype: "cd" }, accountable_attributes_for("TERM_DEPOSITS", "Depository"))
  end

  test "a new account keeps the subtype chosen in setup" do
    assert_equal({ subtype: "home_equity" }, accountable_attributes_for("RESIDENTIAL_MORTGAGES", "Loan", { subtype: "home_equity" }))
  end

  test "a new account gets no subtype without a matching default" do
    assert_empty accountable_attributes_for("TRANS_AND_SAVINGS_ACCOUNTS", "Depository")
    assert_empty accountable_attributes_for("SOMETHING_NEW", "Loan")
    assert_empty accountable_attributes_for("RESIDENTIAL_MORTGAGES", "Depository")
  end

  test "takes the name and bank from the account payload" do
    payload = {
      "accountId" => "x",
      "displayName" => "Everyday",
      "providerName" => "ANZ",
      "productCategory" => "TRANS_AND_SAVINGS_ACCOUNTS"
    }
    openfeed_account = openfeed_items(:one).openfeed_accounts.new

    openfeed_account.upsert_from_openfeed!(payload)

    assert_equal "x", openfeed_account.account_id
    assert_equal "Everyday", openfeed_account.name
    assert_equal "ANZ", openfeed_account.provider
    assert_equal "ANZ", openfeed_account.institution_metadata["name"]
    assert_equal "TRANS_AND_SAVINGS_ACCOUNTS", openfeed_account.account_type
    assert_equal "AUD", openfeed_account.currency
    assert_equal payload, openfeed_account.raw_payload
  end

  test "an account payload without a currency keeps the stored one" do
    @openfeed_account.update!(currency: "NZD")

    @openfeed_account.upsert_from_openfeed!("accountId" => "acc_everyday", "displayName" => "Everyday")

    assert_equal "NZD", @openfeed_account.currency
  end

  test "defaults the currency to Australian dollars" do
    assert_equal "AUD", OpenfeedAccount.currency_for({})
    assert_equal "NZD", OpenfeedAccount.currency_for("currency" => "NZD")
  end

  test "a balance without an amount keeps the stored one" do
    @openfeed_account.upsert_balance!("currency" => "AUD")

    assert_equal 2500, @openfeed_account.current_balance
  end

  test "stores the balances and currency the bank reports" do
    @openfeed_account.upsert_balance!("currentBalance" => "10.50", "availableBalance" => "8.25", "currency" => "NZD")

    assert_equal BigDecimal("10.50"), @openfeed_account.current_balance
    assert_equal BigDecimal("8.25"), @openfeed_account.available_balance
    assert_equal "NZD", @openfeed_account.currency
  end

  test "a loan or card opens with its balance as money owed" do
    @openfeed_account.current_balance = -400_000

    assert_equal 400_000, @openfeed_account.balance_for("Loan")
    assert_equal 400_000, @openfeed_account.balance_for("CreditCard")
  end

  test "a deposit account opens with its balance as reported" do
    @openfeed_account.current_balance = -50

    assert_equal(-50, @openfeed_account.balance_for("Depository"))
  end

  test "an account without a balance opens at zero" do
    @openfeed_account.current_balance = nil

    assert_equal 0, @openfeed_account.balance_for("Depository")
    assert_equal 0, @openfeed_account.balance_for("Loan")
  end

  test "an account skipped in setup no longer awaits it" do
    item = openfeed_items(:one)
    skipped = openfeed_accounts(:home_loan)
    AccountProvider.create!(account: accounts(:depository), provider: @openfeed_account)
    waiting = item.openfeed_accounts.create!(account_id: "acc_waiting", name: "Waiting", currency: "AUD")

    skipped.update!(ignored: true)

    assert_equal [ waiting ], item.openfeed_accounts.needs_setup
    assert_equal 1, item.unlinked_accounts_count
    assert_equal 1, item.linked_accounts_count
    assert_equal 3, item.total_accounts_count
  end

  private

    def accountable_attributes_for(category, accountable_type, chosen = {})
      OpenfeedAccount.new(account_type: category)
        .new_account_attributes(accountable_type, { accountable_attributes: chosen })
        .fetch(:accountable_attributes)
    end
end
