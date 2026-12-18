# frozen_string_literal: true

module Rampsend
  # One API operation, as described by the generated resource tables.
  Operation = Struct.new(
    :id, :http_method, :path, :path_params, :query_params, :deep_object_params, :header_params,
    :body, :idempotency_key, :retry_safe, :two_step, :pagination, :text, :long_poll,
    keyword_init: true
  ) do
    def body?
      body
    end
  end

  # Base class of the generated resources.
  class Resource
    def initialize(client)
      @client = client
    end

    def inspect
      "#<#{self.class.name}>"
    end
  end
end
