# frozen_string_literal: true

class Provider::Openfeed::Auth
  SCOPE = "openid offline_access openfeed-au:data:banking:read"
  CONSENT_URL = "https://app.openfeed.au/grants/disclosure"

  Tokens = Data.define(:access_token, :expires_in, :refresh_token, :grant_id) do
    def inspect = "#<Provider::Openfeed::Auth::Tokens expires_in: #{expires_in}>"
    alias_method :to_s, :inspect
  end

  class << self
    def pkce
      verifier = SecureRandom.urlsafe_base64(32)
      challenge = Base64.urlsafe_encode64(Digest::SHA256.digest(verifier), padding: false)

      [ verifier, challenge ]
    end

    def consent_url(app_id:, redirect_uri:)
      "#{CONSENT_URL}?#{{ appId: app_id, redirectUri: redirect_uri }.to_query}"
    end
  end

  def initialize(issuer:, api_url:, client_id:, connection:)
    @issuer = issuer
    @api_url = api_url
    @client_id = client_id
    @connection = connection
  end

  def authorization_url(redirect_uri:, state:, nonce:, code_challenge:, replace_grant_id: nil)
    params = {
      response_type: "code",
      redirect_uri: redirect_uri,
      scope: SCOPE,
      resource: @api_url,
      code_challenge: code_challenge,
      code_challenge_method: "S256",
      nonce: nonce,
      state: state
    }
    params.merge!(grant_management_action: "replace", grant_id: replace_grant_id) if replace_grant_id

    response = @connection.post_form(endpoint("pushed_authorization_request_endpoint"), params)
    raise unexpected(response) unless response.status.in?([ 200, 201 ])

    query = { client_id: @client_id, request_uri: required(response.body, "request_uri") }.to_query
    "#{endpoint("authorization_endpoint")}?#{query}"
  end

  def exchange_code(code:, code_verifier:, redirect_uri:, nonce:)
    body = request_token(
      grant_type: "authorization_code",
      code: code,
      code_verifier: code_verifier,
      redirect_uri: redirect_uri,
      resource: @api_url
    )
    verify_nonce!(body["id_token"], nonce)

    build_tokens(body)
  end

  def refresh(refresh_token)
    body = request_token(grant_type: "refresh_token", refresh_token: refresh_token)

    build_tokens(body, refresh_token: refresh_token)
  end

  private
    def endpoint(name)
      required(discovery, name)
    end

    def discovery
      @discovery ||= begin
        response = @connection.get("#{@issuer}/.well-known/openid-configuration", access_token: nil)
        raise unexpected(response) unless response.status == 200

        if response.body["issuer"] != @issuer
          raise Provider::Openfeed::ConfigurationError.new("openfeed discovery names another issuer", :issuer_mismatch)
        end

        response.body
      end
    end

    def request_token(params)
      response = @connection.post_form(endpoint("token_endpoint"), params, dpop: true)

      return response.body if response.status == 200

      if response.status == 401 || (response.status == 400 && response.code == "invalid_grant")
        raise unexpected(response, Provider::Openfeed::AuthenticationError, :unauthorized)
      end

      raise unexpected(response)
    end

    # The token arrives straight from the issuer over TLS, so its signature is not checked
    def verify_nonce!(id_token, nonce)
      return if id_token.blank?

      claims, = JWT.decode(id_token, nil, false)
      return if claims["nonce"] == nonce

      raise Provider::Openfeed::AuthenticationError.new("openfeed answered another sign-in", :nonce_mismatch)
    rescue JWT::DecodeError
      raise Provider::Openfeed::AuthenticationError.new("openfeed sent an unreadable id_token", :malformed_response)
    end

    def build_tokens(body, refresh_token: nil)
      Tokens.new(
        access_token: required(body, "access_token"),
        expires_in: body["expires_in"].to_i,
        refresh_token: body["refresh_token"].presence || refresh_token,
        grant_id: body.dig("authorization_details", 0, "grant_id")
      )
    end

    def required(body, key)
      body[key].presence || raise(Provider::Openfeed::Error.new("openfeed response has no #{key}", :malformed_response))
    end

    def unexpected(response, error_class = Provider::Openfeed::Error, error_type = :unexpected_response)
      error_class.new([ "openfeed answered #{response.status}", response.code ].compact.join(": "), error_type)
    end
end
