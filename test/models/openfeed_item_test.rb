require "test_helper"

class OpenfeedItemTest < ActiveSupport::TestCase
  include SqlQueryCapture

  TOKEN_URL = "https://auth.openfeed.au/token"

  setup do
    @item = openfeed_items(:one)
    @item.update!(OpenfeedTestHelper.keys)

    stub_request(:get, "https://auth.openfeed.au/.well-known/openid-configuration").to_return(
      status: 200, body: { issuer: "https://auth.openfeed.au", token_endpoint: TOKEN_URL }.to_json
    )
  end

  test "a new connection gets its own two keys" do
    item = families(:empty).openfeed_items.create!(name: "openfeed")

    app_key, dpop_key = [ item.app_private_key, item.dpop_private_key ].map { |pem| OpenSSL::PKey::RSA.new(pem) }
    assert app_key.private?
    assert dpop_key.private?
    assert_not_equal app_key.to_pem, dpop_key.to_pem
  end

  test "the public key set can be pasted into openfeed" do
    key = JSON.parse(@item.public_jwks)["keys"].sole

    assert_empty %w[kty n e kid] - key.keys
    assert_not key.key?("d")
  end

  test "is registered once it has the app's two ids" do
    assert @item.registered?

    assert_not OpenfeedItem.new(app_id: "", client_id: "app-a1").registered?
    assert_not OpenfeedItem.new(app_id: "a1", client_id: "").registered?
  end

  test "is connected once it has a refresh token and a grant" do
    assert @item.connected?
    assert @item.credentials_configured?

    assert_not OpenfeedItem.new(refresh_token: "", grant_id: "g1").connected?
    assert_not OpenfeedItem.new(refresh_token: "test-refresh", grant_id: "").connected?
  end

  test "only a connection that is signed in takes part in the family sync" do
    keys_only = @item.family.openfeed_items.create!(name: "openfeed")
    without_grant = @item.family.openfeed_items.create!(name: "openfeed", refresh_token: "test-refresh")

    syncable = @item.family.openfeed_items.syncable

    assert_includes syncable, @item
    assert_not_includes syncable, keys_only
    assert_not_includes syncable, without_grant
  end

  test "sums up what is linked and what awaits setup" do
    everyday, home_loan = openfeed_accounts(:everyday), openfeed_accounts(:home_loan)
    assert_equal "0 synced, 2 need setup", OpenfeedItem.find(@item.id).sync_status_summary

    account = @item.family.accounts.create!(name: "Linked", balance: 0, currency: "AUD", accountable: Depository.new)
    AccountProvider.create!(account: account, provider: everyday)
    home_loan.update!(ignored: true)
    assert_equal "1 account synced", OpenfeedItem.find(@item.id).sync_status_summary

    assert_equal "No accounts found", families(:empty).openfeed_items.create!(name: "openfeed").sync_status_summary
  end

  test "names each bank it reaches once" do
    assert_equal "No institutions connected", @item.institution_summary

    @item.openfeed_accounts.each { |openfeed_account| openfeed_account.update!(institution_metadata: { name: "ANZ" }) }

    assert_equal [ { "name" => "ANZ" } ], @item.connected_institutions
    assert_equal "1 institution", @item.institution_summary
  end

  test "asks for sign-in when the last one ended or never reached a grant" do
    assert_not @item.credentials_update_required?

    @item.status = :requires_update
    assert @item.credentials_update_required?

    @item.assign_attributes(status: :good, grant_id: nil)
    assert @item.credentials_update_required?

    @item.refresh_token = nil
    assert_not @item.credentials_update_required?
  end

  test "builds its clients only once they can be used" do
    assert_instance_of Provider::Openfeed::Auth, @item.openfeed_auth
    assert_instance_of Provider::Openfeed, @item.openfeed_provider

    @item.grant_id = nil
    assert_nil @item.openfeed_provider

    @item.client_id = nil
    assert_nil @item.openfeed_auth
  end

  test "stores a sign-in's tokens and marks the connection good" do
    @item.update!(status: :requires_update)

    freeze_time do
      @item.store_tokens!(tokens(access_token: "test-access", refresh_token: "r2", grant_id: "g2", expires_in: 300))

      @item.reload
      assert_equal %w[test-access r2 g2], [ @item.access_token, @item.refresh_token, @item.grant_id ]
      assert_equal 300.seconds.from_now, @item.access_token_expires_at
      assert @item.good?
    end
  end

  test "keeps the grant when a refresh names none" do
    @item.store_tokens!(tokens(grant_id: nil))

    assert_equal "g1", @item.reload.grant_id
  end

  test "reuses an access token that is still good" do
    @item.update!(access_token: "test-access", access_token_expires_at: 5.minutes.from_now)

    assert_equal "test-access", @item.fresh_access_token
    assert_not_requested :post, TOKEN_URL
  end

  test "refreshes an access token about to expire" do
    @item.update!(access_token: "test-access", access_token_expires_at: 30.seconds.from_now)
    stub_refresh

    assert_equal "new-access", @item.fresh_access_token
    assert_requested :post, TOKEN_URL, times: 1
  end

  test "refreshes a token the API just refused" do
    @item.update!(access_token: "test-access", access_token_expires_at: 5.minutes.from_now)
    stub_refresh

    assert_equal "new-access", @item.fresh_access_token(rejected: @item.access_token)
  end

  test "saves a rotated refresh token" do
    stub_refresh(refresh_token: "r2")

    @item.fresh_access_token

    assert_equal "r2", @item.reload.refresh_token
  end

  test "uses tokens another process refreshed meanwhile" do
    first = OpenfeedItem.find(@item.id)
    second = OpenfeedItem.find(@item.id)
    stub_refresh(refresh_token: "r2")
    first.fresh_access_token

    row_locks = capture_sql_queries { assert_equal "new-access", second.fresh_access_token }.grep(/openfeed_items.*FOR UPDATE/m)

    assert_equal 1, row_locks.size
    assert_requested :post, TOKEN_URL, times: 1
  end

  test "a refused refresh asks for sign-in" do
    stub_request(:post, TOKEN_URL).to_return(status: 400, body: { error: "invalid_grant" }.to_json)

    assert_raises(Provider::Openfeed::AuthenticationError) { @item.fresh_access_token }
    assert @item.reload.requires_update?
  end

  test "a refresh that fails for another reason leaves the connection good" do
    stub_request(:post, TOKEN_URL).to_return(status: 400, body: { error: "invalid_request" }.to_json)

    error = assert_raises(Provider::Openfeed::Error) { @item.fresh_access_token }

    assert_not_kind_of Provider::Openfeed::AuthenticationError, error
    assert @item.reload.good?
    assert_equal "test-refresh", @item.refresh_token
  end

  test "secrets are encrypted at rest" do
    skip "Active Record encryption is not configured" unless OpenfeedItem.encryption_ready?

    @item.update!(refresh_token: "test-refresh-2")

    stored = OpenfeedItem.connection.select_value(OpenfeedItem.where(id: @item.id).select(:refresh_token).to_sql)
    assert_not_equal "test-refresh-2", stored
    assert_equal "test-refresh-2", @item.reload.refresh_token
  end

  test "imports with the sync's own clock" do
    sync = Sync.new
    fetched_at = Time.current
    importer_class = mock
    importer_class.expects(:new)
      .with(@item, openfeed_provider: instance_of(Provider::Openfeed), sync: sync, fetched_at: fetched_at)
      .returns(stub(import: { success: true }))

    stub_const(OpenfeedItem, :Importer, importer_class) do
      assert_equal({ success: true }, @item.import_latest_openfeed_data(sync: sync, fetched_at: fetched_at))
    end
  end

  test "an import without a sign-in is refused and logged" do
    @item.update!(refresh_token: nil)

    assert_difference -> { DebugLogEntry.where(provider_key: "openfeed").count }, 1 do
      error = assert_raises(StandardError) { @item.import_latest_openfeed_data }
      assert_equal I18n.t("openfeed_items.errors.provider_not_configured"), error.message
    end
  end

  test "a signed-in connection without the app's ids is not configured" do
    { app_id: "a1", client_id: "app-a1" }.each do |attribute, value|
      @item.update!(attribute => "")

      assert_nil @item.openfeed_provider
      error = assert_raises(StandardError) { @item.import_latest_openfeed_data }
      assert_equal I18n.t("openfeed_items.errors.provider_not_configured"), error.message

      @item.update!(attribute => value)
    end
  end

  test "an account that fails processing does not stop the others" do
    everyday, home_loan = openfeed_accounts(:everyday, :home_loan)
    AccountProvider.create!(account: accounts(:depository), provider: everyday)
    AccountProvider.create!(account: accounts(:loan), provider: home_loan)
    as_of = Date.new(2026, 3, 11)
    failing = mock
    failing.stubs(:process).raises(StandardError, "boom")
    processor_class = mock
    processor_class.expects(:new).with(everyday, as_of: as_of).returns(failing)
    processor_class.expects(:new).with(home_loan, as_of: as_of).returns(stub(process: { success: true }))

    results = nil
    assert_difference -> { DebugLogEntry.where(provider_key: "openfeed").count }, 1 do
      stub_const(OpenfeedAccount, :Processor, processor_class) do
        results = @item.process_accounts(as_of: as_of)
      end
    end

    assert_equal({ everyday.id => false, home_loan.id => true }, results.to_h { |result| result.values_at(:openfeed_account_id, :success) })
  end

  test "schedules a sync for each linked account" do
    AccountProvider.create!(account: accounts(:depository), provider: openfeed_accounts(:everyday))
    parent_sync = Sync.create!(syncable: @item)
    Account.any_instance.expects(:sync_later)
      .with(parent_sync: parent_sync, window_start_date: nil, window_end_date: nil).once

    assert_equal [ { account_id: accounts(:depository).id, success: true } ], @item.schedule_account_syncs(parent_sync: parent_sync)
  end

  private
    def tokens(**attributes)
      Provider::Openfeed::Auth::Tokens.new(
        access_token: "new-access", expires_in: 300, refresh_token: "test-refresh", grant_id: "g1", **attributes
      )
    end

    def stub_refresh(**attributes)
      stub_request(:post, TOKEN_URL).to_return(
        status: 200, body: { access_token: "new-access", expires_in: 300, **attributes }.to_json
      )
    end
end
