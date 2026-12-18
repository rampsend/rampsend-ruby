# frozen_string_literal: true

module Rampsend
  # A request to confirm a two-step change (see Response#confirmation).
  Confirmation = Struct.new(:confirm_token, :summary, :expires_at, :action_required, :counts, :warnings, keyword_init: true)

  # A successful API answer: the parsed JSON (string or symbol keys) plus status and headers.
  class Response
    include Enumerable

    attr_reader :status, :headers, :data

    def initialize(status:, headers:, data:, pager: nil)
      @status = status
      @headers = headers
      @data = data
      @pager = pager
    end

    # The X-Request-Id of this call (quote it when asking for support).
    def request_id
      headers["x-request-id"]
    end

    def [](key)
      data.is_a?(Hash) ? data[key] : (key.is_a?(Integer) ? data[key] : nil)
    end

    def dig(*keys)
      data.respond_to?(:dig) ? data.dig(*keys) : nil
    end

    def key?(key)
      data.is_a?(Hash) && data.key?(key)
    end

    def each(&block)
      data.each(&block)
    end

    def to_h
      data.is_a?(Hash) ? data : {}
    end

    def to_a
      data.is_a?(Array) ? data : to_h.to_a
    end

    # Two-step operations: the API's request for a person's agreement (nothing changed yet),
    # or nil when this answer is the change itself. Show `summary`, and only after the person
    # agrees repeat the same call with `confirm_token:` in params. The SDK never confirms.
    def confirmation
      return nil unless data.is_a?(Hash)

      token = data["confirm_token"]
      return nil unless token.is_a?(String) && !token.empty? && data["confirmed"] != true

      Confirmation.new(
        confirm_token: token,
        summary: Array(data["summary"]).grep(String),
        expires_at: data["expires_at"],
        action_required: data["action_required"],
        counts: data["counts"].is_a?(Hash) ? data["counts"].to_h : {},
        warnings: Array(data["warnings"]).grep(String)
      )
    end

    def confirmation_required?
      !confirmation.nil?
    end

    # For list calls: every item from this page on, fetching further pages as needed.
    def auto_paging_each(&block)
      raise Error, "this response is not paginated" unless @pager

      enum = @pager.call(self)
      block ? enum.each(&block) : enum
    end

    def inspect
      "#<#{self.class.name} status=#{status} request_id=#{request_id.inspect} data=#{data.inspect}>"
    end
    alias to_s inspect
  end
end
