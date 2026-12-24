# frozen_string_literal: true

class OpenfeedAccount::Transactions::Processor
  include OpenfeedAccount::DataHelpers

  attr_reader :openfeed_account

  def initialize(openfeed_account)
    @openfeed_account = openfeed_account
  end

  def process
    rows = openfeed_account.raw_transactions_payload || []
    imported = 0
    skipped = 0
    errors = []

    rows.each do |row|
      process_transaction(row) ? imported += 1 : skipped += 1
    rescue => e
      errors << { transaction_id: row["transactionId"], error_class: e.class.name, error: e.message }
    end

    result = {
      success: errors.empty?,
      total: rows.size,
      imported: imported,
      skipped: skipped,
      failed: errors.size,
      errors: errors
    }

    capture_incomplete(result) if skipped.positive? || errors.any?
    trim_stored_transactions(rows) if account && errors.empty?

    result
  end

  private

    def account
      openfeed_account.current_account
    end

    def family
      openfeed_account.openfeed_item.family
    end

    def import_adapter
      @import_adapter ||= Account::ProviderImportAdapter.new(account)
    end

    # Returns nil for a row that is skipped
    def process_transaction(row)
      return if account.nil? || row["transactionId"].blank? || row["status"] == "PENDING"

      amount = parse_decimal(row["amount"])
      date = transaction_date(row, time_zone: family.resolved_time_zone)
      return if amount.nil? || date.nil?

      import_adapter.import_transaction(
        external_id: "openfeed_#{row["transactionId"]}",
        amount: -amount, # openfeed reports money out as negative
        currency: account.currency,
        date: date,
        name: name_for(row),
        source: "openfeed",
        merchant: merchant_for(row),
        notes: row["reference"].presence,
        extra: { "openfeed" => metadata_for(row) },
        replace_extra_namespaces: [ "openfeed" ]
      )
    end

    def name_for(row)
      name = row.values_at("merchantName", "description").compact_blank.uniq.join(" - ").presence ||
        row["transactionType"].presence ||
        I18n.t("transactions.unknown_name")
      name.first(255)
    end

    def merchant_for(row)
      merchant_name = row["merchantName"].to_s.strip
      return if merchant_name.blank?

      import_adapter.find_or_create_merchant(
        provider_merchant_id: "openfeed_merchant_#{Digest::SHA256.hexdigest(merchant_name.downcase)[0, 32]}",
        name: merchant_name,
        source: "openfeed"
      )
    end

    def metadata_for(row)
      {
        "transaction_type" => row["transactionType"],
        "merchant_category_code" => row["merchantCategoryCode"],
        "reference" => row["reference"],
        "biller_code" => row["billerCode"],
        "biller_name" => row["billerName"],
        "apca_number" => row["apcaNumber"]
      }.compact_blank
    end

    # Rows older than the importer's overlap are not fetched again, so once imported
    # they are only read to find the same entries. The importer counts back from the
    # newest dated row, which always stays.
    def trim_stored_transactions(rows)
      dates = rows.map { |row| transaction_date(row, time_zone: "UTC") }
      newest = dates.compact.max
      return if newest.nil?

      cutoff = newest - OpenfeedItem::Importer::INCREMENTAL_OVERLAP_DAYS.days
      kept = rows.zip(dates).filter_map { |row, date| row if date.nil? || date >= cutoff }
      openfeed_account.upsert_openfeed_transactions_snapshot!(kept) if kept.size < rows.size
    end

    def capture_incomplete(result)
      DebugLogEntry.capture(
        category: "provider_sync",
        level: result[:success] ? "info" : "warn",
        message: "openfeed transaction processing completed with skipped or failed rows",
        source: self.class.name,
        provider_key: "openfeed",
        family: family,
        account_provider: openfeed_account.account_provider,
        metadata: {
          openfeed_account_id: openfeed_account.id,
          **result.slice(:total, :imported, :skipped, :failed),
          errors: result[:errors].first(10)
        }
      )
    end
end
