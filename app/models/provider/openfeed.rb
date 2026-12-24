# frozen_string_literal: true

class Provider::Openfeed
  MAX_PAGES = 50 # safety cap so a bad next link can never loop forever
  END_OF_LIST = "no_records_found_at_offset_limit"

  class Error < StandardError
    attr_reader :error_type

    # Names only the status and code, because the body can hold account data
    def self.from_response(response, error_type = :unexpected_response)
      new([ "openfeed answered #{response.status}", response.code ].compact.join(": "), error_type)
    end

    def initialize(message, error_type = :unknown)
      super(message)
      @error_type = error_type
    end
  end

  class ConfigurationError < Error; end
  # The sign-in has ended
  class AuthenticationError < Error; end
  class GrantRequiredError < AuthenticationError; end
  class CreditsExhaustedError < Error; end
  class BalanceUnavailableError < Error; end
  class RateLimitError < Error; end
  class ServerError < Error; end

  # token_source returns an access token, and a new one when given the token openfeed rejected
  def initialize(api_url:, connection:, token_source:)
    @api_url = api_url
    @connection = connection
    @token_source = token_source
  end

  def list_accounts
    list(accounts_url)
  end

  def get_account_detail(account_id)
    find(account_url(account_id))
  end

  def get_balance(account_id)
    find("#{account_url(account_id)}/balance")
  end

  def get_transactions(account_id:, oldest_date:)
    list("#{account_url(account_id)}/transactions?oldestDate=#{oldest_date.iso8601}")
  end

  private
    def accounts_url
      "#{@api_url}/v1/banking/accounts"
    end

    # openfeed ids can end in "=", which it expects unescaped in the path
    def account_url(account_id)
      "#{accounts_url}/#{account_id}"
    end

    def find(url)
      response = get(url)
      raise unexpected(response) unless response.status == 200

      data(response, Hash)
    end

    def list(url)
      results = []

      MAX_PAGES.times do
        response = get(url)
        return results if response.code == END_OF_LIST
        raise unexpected(response) unless response.status == 200

        results.concat(data(response, Array))
        link = next_link(response)
        return results if link.blank?

        url = next_url(url, link)
      end

      raise Error.new("openfeed sent more than #{MAX_PAGES} pages", :too_many_pages)
    end

    def get(url)
      token = @token_source.call
      response = @connection.get(url, access_token: token)
      return response unless response.status == 401

      @connection.get(url, access_token: @token_source.call(rejected: token))
    end

    def data(response, type)
      data = response.body["data"]
      return data if data.is_a?(type)

      raise Error.new("openfeed sent a response without usable data", :malformed)
    end

    def next_link(response)
      links = response.body["links"] || {}
      return links["next"] if links.is_a?(Hash)

      raise Error.new("openfeed sent a response without usable links", :malformed)
    end

    # The access token goes to every page, so paging must stay on the API's origin
    def next_url(url, link)
      target = URI.join(url, link)
      return target.to_s if origin(target) == origin(URI(@api_url))

      raise Error.new("openfeed sent a next link to another origin", :bad_link)
    rescue URI::Error
      # The original error quotes the link, which holds the account id
      raise Error.new("openfeed sent an unreadable next link", :bad_link), cause: nil
    end

    def origin(uri)
      [ uri.scheme, uri.host, uri.port ]
    end

    def unexpected(response)
      error_class, error_type = classify(response)
      error_class.from_response(response, error_type)
    end

    def classify(response)
      case [ response.status, response.code ]
      in [ 401, _ ] then [ AuthenticationError, :unauthorized ]
      in [ 402, _ ] then [ CreditsExhaustedError, :credits_exhausted ]
      in [ 403, "disclosure_grant_required" ] then [ GrantRequiredError, :grant_required ]
      in [ 403, "balance_unavailable" ] then [ BalanceUnavailableError, :balance_unavailable ]
      in [ 404, _ ] then [ Error, :not_found ]
      else [ Error, :unexpected_response ]
      end
    end
end
