require "test_helper"

class SimplefinAccount::Liabilities::LoanProcessorTest < ActiveSupport::TestCase
  setup do
    @family = families(:dylan_family)
    @loan = accounts(:loan).loan
    @loan.update!(rate_type: "variable", interest_rate: 6.1, start_date: Date.new(2020, 1, 1))

    @simplefin_account = SimplefinAccount.create!(
      simplefin_item: SimplefinItem.create!(
        family: @family,
        name: "SimpleFIN",
        access_url: "https://example.com/token"
      ),
      name: "Home Loan",
      account_id: "loan_1",
      currency: "USD",
      account_type: "loan",
      current_balance: 500_000
    )
    accounts(:loan).update!(simplefin_account: @simplefin_account)
  end

  test "records a changed rate on the day it is seen" do
    travel_to Time.utc(2026, 3, 10, 12) do
      process "interest-rate" => "6.35"
    end

    assert_equal 6.1, @loan.interest_rate
    assert_equal({ "2026-03-10" => "6.35" }, @loan.variable_rate_schedule)
    assert_equal "simplefin", @loan.data_enrichments.find_by!(attribute_name: "variable_rate_schedule").source
  end

  test "dates a change by the family's calendar" do
    @family.update!(timezone: "Australia/Sydney")

    travel_to Time.utc(2026, 3, 10, 20) do
      process "interest-rate" => "6.35"
    end

    assert_equal [ "2026-03-11" ], @loan.variable_rate_schedule.keys
  end

  test "records a rate once however often it is reported" do
    travel_to(Time.utc(2026, 3, 10, 12)) { process "interest-rate" => "6.35" }
    travel_to(Time.utc(2026, 3, 11, 12)) { process "interest-rate" => "6.35" }

    assert_equal({ "2026-03-10" => "6.35" }, @loan.variable_rate_schedule)
  end

  test "keeps earlier changes when the rate moves again" do
    travel_to(Time.utc(2026, 3, 10, 12)) { process "interest-rate" => "6.35" }
    travel_to(Time.utc(2026, 5, 10, 12)) { process "interest-rate" => "6.1" }

    assert_equal({ "2026-03-10" => "6.35", "2026-05-10" => "6.1" }, @loan.variable_rate_schedule)
  end

  test "reads the rate from an account as the server sends it" do
    @simplefin_account.upsert_simplefin_snapshot!(
      "id" => "loan_1",
      "name" => "Home Loan",
      "currency" => "USD",
      "balance" => "500000.00",
      "balance-date" => Time.utc(2026, 3, 10).to_i,
      "extra" => { "account-open-date" => 978360153, "interest-rate" => "6.35" }
    )

    travel_to(Time.utc(2026, 3, 10, 12)) { process @simplefin_account.extra }

    assert_equal({ "2026-03-10" => "6.35" }, @loan.variable_rate_schedule)
  end

  test "does not record an unchanged rate" do
    process "interest-rate" => "6.10"

    assert_empty @loan.variable_rate_schedule
  end

  test "sets the base rate when the loan has none" do
    @loan.update!(interest_rate: nil)

    process "interest-rate" => 6.35

    assert_equal 6.35, @loan.interest_rate
    assert_empty @loan.variable_rate_schedule
  end

  test "leaves a schedule the user has edited" do
    @loan.lock_attr!(:variable_rate_schedule)

    process "interest-rate" => "6.35"

    assert_empty @loan.variable_rate_schedule
  end

  test "leaves a blank base rate the user has locked" do
    @loan.update!(interest_rate: nil)
    @loan.lock_attr!(:interest_rate)

    process "interest-rate" => "6.35"

    assert_nil @loan.interest_rate
    assert_empty @loan.variable_rate_schedule
  end

  test "leaves a loan with no rate type" do
    @loan.update!(rate_type: nil)

    process "interest-rate" => "6.35"

    assert_equal 6.1, @loan.interest_rate
    assert_empty @loan.variable_rate_schedule
  end

  test "leaves a fixed loan" do
    @loan.update!(rate_type: "fixed")

    process "interest-rate" => "6.35"

    assert_equal 6.1, @loan.interest_rate
    assert_empty @loan.variable_rate_schedule
  end

  test "ignores a missing or unusable rate" do
    [ nil, [], {}, { "interest-rate" => "" }, { "interest-rate" => "n/a" }, { "interest-rate" => "150" }, { "interest-rate" => "-1" } ].each do |extra|
      process extra

      assert_equal 6.1, @loan.interest_rate, "wrote a rate from #{extra.inspect}"
      assert_empty @loan.variable_rate_schedule, "recorded a change from #{extra.inspect}"
    end
  end

  test "logs a rate the loan refuses" do
    @loan.update!(start_date: Date.new(2026, 3, 11))

    travel_to Time.utc(2026, 3, 10, 12) do
      assert_difference -> { DebugLogEntry.where(provider_key: "simplefin").count }, 1 do
        process "interest-rate" => "6.35"
      end
    end

    assert_empty @loan.variable_rate_schedule
  end

  private
    def process(extra)
      @simplefin_account.update!(extra: extra)
      SimplefinAccount::Processor.new(@simplefin_account).process
      @loan = Loan.find(@loan.id)
    end
end
