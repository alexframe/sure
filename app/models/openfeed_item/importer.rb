# frozen_string_literal: true

class OpenfeedItem::Importer
  include SyncStats::Collector
  include OpenfeedAccount::DataHelpers

  DEFAULT_INITIAL_HISTORY_DAYS = 90
  INCREMENTAL_OVERLAP_DAYS = 7 # catches transactions the bank posts late

  # These end the whole import. Any other error costs only the account it happened on.
  FATAL_ERRORS = [ Provider::Openfeed::AuthenticationError, Provider::Openfeed::CreditsExhaustedError ].freeze

  attr_reader :openfeed_item, :openfeed_provider, :sync, :fetched_at

  def initialize(openfeed_item, openfeed_provider:, sync: nil, fetched_at: Time.current)
    @openfeed_item = openfeed_item
    @openfeed_provider = openfeed_provider
    @sync = sync
    @fetched_at = fetched_at
  end

  def import
    openfeed_accounts = import_accounts
    import_balances(openfeed_accounts)

    linked_accounts = openfeed_accounts.select(&:account_provider)
    linked_accounts.each { |openfeed_account| import_transactions(openfeed_account) }
    linked_accounts.each { |openfeed_account| import_loan_details(openfeed_account) }

    merge_sync_stats(sync, stats)

    accounts_failed, transactions_failed = stats.values_at("accounts_failed", "transactions_failed")
    {
      success: accounts_failed.zero? && transactions_failed.zero?,
      accounts_failed: accounts_failed,
      transactions_failed: transactions_failed
    }
  rescue Provider::Openfeed::AuthenticationError
    openfeed_item.update!(status: :requires_update)
    raise
  end

  private

    def stats
      @stats ||= {
        "accounts_failed" => 0,
        "balances_failed" => 0,
        "transactions_failed" => 0,
        "account_details_failed" => 0
      }
    end

    # Returns the stored accounts openfeed still lists. A linked account it no longer
    # lists is kept, but its data is no longer shared, so nothing is requested for it.
    def import_accounts
      accounts_data = openfeed_provider.list_accounts
      listed_ids = accounts_data.filter_map { |account_data| account_data["accountId"].presence }

      accounts_data.each { |account_data| import_account(account_data) }

      prune_removed_accounts(listed_ids)

      openfeed_item.openfeed_accounts
        .where(account_id: listed_ids)
        .includes(account_provider: :account)
        .order(:created_at)
        .to_a
    end

    # Built outside the item's association, where an account that cannot be stored
    # would make every later save of the item fail.
    def import_account(account_data)
      openfeed_account = OpenfeedAccount.find_or_initialize_by(
        openfeed_item_id: openfeed_item.id,
        account_id: account_data["accountId"]
      )
      count_failure("accounts_failed", "Failed to store an openfeed account", openfeed_account, bank: account_data["providerName"]) do
        openfeed_account.upsert_from_openfeed!(account_data)
      end
    end

    # An empty list is not trusted to mean that every account was removed
    def prune_removed_accounts(listed_ids)
      return if listed_ids.empty?

      openfeed_item.openfeed_accounts.without_linked.where.not(account_id: listed_ids).each do |openfeed_account|
        openfeed_account.destroy
      rescue => e
        capture_failure("Failed to remove an openfeed account that is no longer listed",
                        openfeed_account_id: openfeed_account.id, error_class: e.class.name, error: e.message)
      end
    end

    def import_balances(openfeed_accounts)
      wanted_accounts = openfeed_accounts.reject { |openfeed_account| openfeed_account.ignored? && openfeed_account.account_provider.nil? }
      failures = wanted_accounts.filter_map do |openfeed_account|
        openfeed_account.upsert_balance!(openfeed_provider.get_balance(openfeed_account.account_id))
        nil
      rescue *FATAL_ERRORS
        raise
      rescue Provider::Openfeed::BalanceUnavailableError
        nil
      rescue => e
        { openfeed_account_id: openfeed_account.id, error_class: e.class.name, error: e.message }
      end
      return if failures.empty?

      stats["balances_failed"] = failures.size
      capture_failure("Failed to fetch openfeed balances; keeping the previous ones", failures: failures)
    end

    def import_transactions(openfeed_account)
      count_failure("transactions_failed", "Failed to import openfeed transactions", openfeed_account) do
        stored = openfeed_account.raw_transactions_payload || []
        fetched = openfeed_provider.get_transactions(
          account_id: openfeed_account.account_id,
          oldest_date: oldest_transaction_date(openfeed_account, stored)
        )
        openfeed_account.upsert_openfeed_transactions_snapshot!(merge_transactions(stored, fetched))
      end
    end

    def import_loan_details(openfeed_account)
      return unless openfeed_account.current_account&.accountable_type == "Loan"

      count_failure("account_details_failed", "Failed to fetch openfeed loan details", openfeed_account) do
        detail = openfeed_provider.get_account_detail(openfeed_account.account_id)
        openfeed_account.upsert_account_details!(detail, fetched_at: fetched_at)
      end
    end

    # Counting back from the newest stored row, not only from the last sync, rereads
    # what was missed while this account failed or was not listed. An account with nothing
    # imported since it was linked needs its whole history: imported rows do not stay stored.
    def oldest_transaction_date(openfeed_account, stored)
      if stored.any? && openfeed_item.last_synced_at && imported_since_linked?(openfeed_account)
        newest_stored = stored.filter_map { |row| transaction_date(row, time_zone: "UTC") }.max
        [ newest_stored, openfeed_item.last_synced_at.to_date ].compact.min - INCREMENTAL_OVERLAP_DAYS.days
      else
        openfeed_account.sync_start_date ||
          openfeed_item.sync_start_date&.to_date ||
          DEFAULT_INITIAL_HISTORY_DAYS.days.ago.to_date
      end
    end

    # Entries older than the link may be another openfeed account's
    def imported_since_linked?(openfeed_account)
      linked_at = openfeed_account.account_provider.created_at
      openfeed_account.current_account.entries.exists?(source: "openfeed", created_at: linked_at..)
    end

    def merge_transactions(stored, fetched)
      (stored + fetched).index_by { |row| row["transactionId"] }.values
    end

    def count_failure(stat, message, openfeed_account, **metadata)
      yield
    rescue *FATAL_ERRORS
      raise
    rescue => e
      stats[stat] += 1
      capture_failure(message, account_provider: openfeed_account.account_provider,
                      openfeed_account_id: openfeed_account.id, error_class: e.class.name, error: e.message, **metadata)
    end

    def capture_failure(message, account_provider: nil, **metadata)
      DebugLogEntry.capture(
        category: "provider_sync",
        level: "warn",
        message: message,
        source: self.class.name,
        provider_key: "openfeed",
        family: openfeed_item.family,
        account_provider: account_provider,
        metadata: { openfeed_item_id: openfeed_item.id, **metadata }
      )
    end
end
