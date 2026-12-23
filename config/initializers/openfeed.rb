# openfeed integration runtime configuration
Rails.application.configure do
  config.x.openfeed.issuer = ENV.fetch("OPENFEED_ISSUER", "https://auth.openfeed.au").chomp("/")
  config.x.openfeed.api_url = ENV.fetch("OPENFEED_API_URL", "https://api.openfeed.au").chomp("/")
end
