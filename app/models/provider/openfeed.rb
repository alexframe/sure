# frozen_string_literal: true

class Provider::Openfeed
  class Error < StandardError
    attr_reader :error_type

    def initialize(message, error_type = :unknown)
      super(message)
      @error_type = error_type
    end
  end

  class ConfigurationError < Error; end
  # The sign-in has ended
  class AuthenticationError < Error; end
  # 403 disclosure_grant_required
  class GrantRequiredError < AuthenticationError; end
  # 402 credit_exhausted
  class CreditsExhaustedError < Error; end
  # 403 balance_unavailable
  class BalanceUnavailableError < Error; end
  class RateLimitError < Error; end
  class ServerError < Error; end
end
