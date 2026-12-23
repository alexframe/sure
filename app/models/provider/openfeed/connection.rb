# frozen_string_literal: true

class Provider::Openfeed::Connection
  include HTTParty

  headers "User-Agent" => "Sure Finance openfeed Client", "Accept" => "application/json"
  # Net::HTTP resends a failed GET by itself, which would reuse a single-use proof
  default_options.merge!(
    verify: true, ssl_verify_mode: OpenSSL::SSL::VERIFY_PEER, timeout: 15,
    follow_redirects: false, max_retries: 0, foul: true
  )

  MAX_RETRIES = 3
  INITIAL_RETRY_DELAY = 2 # seconds
  ASSERTION_TYPE = "urn:ietf:params:oauth:client-assertion-type:jwt-bearer"
  NONCE_ERROR = "use_dpop_nonce"

  Response = Data.define(:status, :code, :body) do
    def inspect = "#<Provider::Openfeed::Connection::Response #{[ status, code ].compact.join(" ")}>"
    alias_method :to_s, :inspect
  end

  def initialize(proofs:)
    @proofs = proofs
    @nonces = {}
  end

  # A nil access_token sends a plain request, as discovery needs
  def get(url, access_token:)
    request(url) do
      headers = {}
      if access_token
        headers = { "Authorization" => "DPoP #{access_token}", "DPoP" => proof("GET", url, access_token: access_token) }
      end

      self.class.get(url, headers: headers)
    end
  end

  def post_form(url, params, dpop: false)
    request(url) do
      body = params.merge(
        client_id: @proofs.client_id,
        client_assertion_type: ASSERTION_TYPE,
        client_assertion: @proofs.client_assertion
      )

      self.class.post(url, headers: dpop ? { "DPoP" => proof("POST", url) } : {}, body: body)
    end
  end

  private
    def request(url, &attempt)
      retries = 0
      nonce_retried = false

      begin
        response = perform(url, &attempt)
        if !nonce_retried && nonce_required?(response)
          nonce_retried = true
          response = perform(url, &attempt)
        end

        raise_transient_failure(response)
        build_response(response)
      rescue HTTParty::NetworkError, Provider::Openfeed::Error => e
        retries += 1
        reason = failure_reason(e)
        if retries > MAX_RETRIES
          Rails.logger.error("openfeed API: request failed after #{MAX_RETRIES} retries: #{reason}")
          raise if e.is_a?(Provider::Openfeed::Error)
          raise Provider::Openfeed::Error.new("openfeed could not be reached", :network_error)
        end

        delay = INITIAL_RETRY_DELAY * 2**(retries - 1)
        Rails.logger.warn(
          "openfeed API: request failed (attempt #{retries}/#{MAX_RETRIES}): #{reason}. Retrying in #{delay}s..."
        )
        sleep(delay)
        retry
      end
    end

    def failure_reason(error)
      return "#{error.class}: #{error.message}" if error.is_a?(Provider::Openfeed::Error)

      (error.cause || error).class.name
    end

    def perform(url)
      response = yield
      nonce = response.headers["dpop-nonce"]
      @nonces[origin(url)] = nonce if nonce.present?
      response
    end

    def proof(method, url, access_token: nil)
      @proofs.dpop(method: method, url: url, access_token: access_token, nonce: @nonces[origin(url)])
    end

    def origin(url)
      URI(url).origin
    end

    def nonce_required?(response)
      return false if response.headers["dpop-nonce"].blank?

      error_code(parse(response)) == NONCE_ERROR || response.headers["www-authenticate"].to_s.include?(NONCE_ERROR)
    end

    def raise_transient_failure(response)
      case response.code
      when 429
        raise Provider::Openfeed::RateLimitError.new("openfeed rate limit exceeded", :rate_limited)
      when 500..599
        raise Provider::Openfeed::ServerError.new("openfeed server error (#{response.code})", :server_error)
      when 403
        # openfeed gives a reason with every lasting refusal
        return if response.body.present?
        raise Provider::Openfeed::Error.new("openfeed refused the request without a reason", :access_forbidden)
      end
    end

    def build_response(response)
      body = parse(response)
      Response.new(status: response.code, code: error_code(body), body: body)
    end

    def parse(response)
      body = JSON.parse(response.body.to_s)
      body.is_a?(Hash) ? body : {}
    rescue JSON::ParserError
      {}
    end

    # Codes reach error messages, so free text is never treated as one
    def error_code(body)
      body.values_at("error", "code").find { |value| value.is_a?(String) && value.match?(/\A\w{1,64}\z/) }
    end
end
