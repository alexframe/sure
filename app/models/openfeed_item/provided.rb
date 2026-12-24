# frozen_string_literal: true

module OpenfeedItem::Provided
  extend ActiveSupport::Concern

  def openfeed_auth
    return nil unless registered?

    Provider::Openfeed::Auth.new(
      issuer: openfeed_config.issuer,
      api_url: openfeed_config.api_url,
      client_id: client_id,
      connection: openfeed_connection
    )
  end

  def openfeed_provider
    return nil unless registered? && connected?

    Provider::Openfeed.new(
      api_url: openfeed_config.api_url,
      connection: openfeed_connection,
      token_source: method(:fresh_access_token)
    )
  end

  private
    def openfeed_connection
      Provider::Openfeed::Connection.new(
        proofs: Provider::Openfeed::Proofs.new(
          client_id: client_id,
          issuer: openfeed_config.issuer,
          app_key: app_private_key,
          dpop_key: dpop_private_key
        )
      )
    end

    def openfeed_config
      Rails.configuration.x.openfeed
    end
end
