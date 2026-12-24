# frozen_string_literal: true

require "test_helper"

class OpenfeedItem::SyncerTest < ActiveSupport::TestCase
  setup do
    @item = openfeed_items(:one)
    @syncer = OpenfeedItem::Syncer.new(@item)
  end

  test "dates what it finds by the family's calendar" do
    @item.family.update!(timezone: "Australia/Sydney")
    AccountProvider.create!(account: accounts(:depository), provider: openfeed_accounts(:everyday))
    sync = Sync.create!(syncable: @item)

    travel_to Time.utc(2026, 3, 10, 20) do
      @item.expects(:import_latest_openfeed_data).with(sync: sync, fetched_at: Time.current).returns(success: true)
      @item.expects(:process_accounts).with(as_of: Date.new(2026, 3, 11)).returns([])

      @syncer.perform_sync(sync)
    end
  end

  test "a sign-in failure is a credentials error" do
    Sentry.stubs(:capture_exception)
    @item.stubs(:import_latest_openfeed_data).raises(Provider::Openfeed::AuthenticationError.new("refused", :unauthorized))

    error = assert_raises(ProviderItem::Syncer::SafeSyncError) { @syncer.perform_sync(Sync.create!(syncable: @item)) }
    assert_equal I18n.t("openfeed_items.syncer.credentials_invalid"), error.message

    @item.stubs(:import_latest_openfeed_data).raises(Provider::Openfeed::ServerError.new("down", :server_error))

    error = assert_raises(ProviderItem::Syncer::SafeSyncError) { @syncer.perform_sync(Sync.create!(syncable: @item)) }
    assert_equal I18n.t("openfeed_items.syncer.failed"), error.message
  end

  test "used-up credits are named, not reported as a general failure" do
    Sentry.stubs(:capture_exception)
    @item.stubs(:import_latest_openfeed_data).raises(Provider::Openfeed::CreditsExhaustedError.new("openfeed answered 402", :credits_exhausted))

    error = assert_raises(ProviderItem::Syncer::SafeSyncError) { @syncer.perform_sync(Sync.create!(syncable: @item)) }

    assert_equal "Your openfeed credits have run out. Add more at openfeed.au to keep syncing.", error.message
  end

  test "an account skipped in setup is not awaiting it" do
    @item.stubs(:import_latest_openfeed_data).returns(success: true)
    @item.openfeed_accounts.update_all(ignored: true)

    @syncer.perform_sync(Sync.create!(syncable: @item))
    assert_not @item.reload.pending_account_setup?

    openfeed_accounts(:everyday).update!(ignored: false)
    @syncer.perform_sync(Sync.create!(syncable: @item))
    assert @item.reload.pending_account_setup?
  end
end
