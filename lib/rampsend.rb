# frozen_string_literal: true

require_relative "rampsend/version"
require_relative "rampsend/errors"
require_relative "rampsend/util"
require_relative "rampsend/response"
require_relative "rampsend/operation"
require_relative "rampsend/transport"
require_relative "rampsend/generated/index"
require_relative "rampsend/client"
require_relative "rampsend/webhook"
require_relative "rampsend/webhooks_verify"

# The official Ruby library for the Rampsend API.
module Rampsend
  class << self
    # A shared client built from RAMPSEND_API_KEY (or Rampsend.api_key = ...).
    def client
      @client ||= Client.new(api_key: @api_key)
    end

    def api_key=(key)
      @api_key = key
      @client = nil
    end
  end
end

require_relative "rampsend/rails" if defined?(::Rails::Railtie)
