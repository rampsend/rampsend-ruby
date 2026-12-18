# frozen_string_literal: true

require "erb"
require "json"
require "securerandom"
require "time"
require "uri"

module Rampsend
  # A connection to the Rampsend API.
  #
  #   client = Rampsend::Client.new(api_key: ENV["RAMPSEND_API_KEY"])
  #   client.emails.send(from: "Acme <hi@acme.com>", to: "ada@example.com", subject: "Hi", html: "<p>Hi</p>")
  #
  # Every resource method takes path ids first, then a params Hash (the JSON body for POST, PUT,
  # PATCH and DELETE-with-body; else the query string), then an options Hash:
  #   idempotency_key: your own key (ops that accept one get a generated key otherwise)
  #   timeout:         timeout in seconds for this call
  #   max_retries:     retries for this call (0-5)
  #   headers:         extra request headers (Authorization, Content-Type and User-Agent can't be overridden)
  #   query:           query parameters for a call that also has a body
  # plus the operation's own header options (batch_validation:, if_match:).
  class Client
    include GeneratedResources

    DEFAULT_BASE_URL = "https://app.rampsend.com/api/v1"
    DEFAULT_MAX_RETRIES = 2
    DEFAULT_OPEN_TIMEOUT = 10
    DEFAULT_TIMEOUT = 30
    DEFAULT_MAX_PAGES = 10_000
    MAX_RETRIES_CAP = 5
    MAX_BODY_BYTES = 4_000_000
    MAX_RESPONSE_BYTES = 50 * 1024 * 1024
    MAX_RETRY_AFTER = 60
    BACKOFF_BASE = 0.5
    BACKOFF_CAP = 8.0

    LOCAL_HOSTS = %w[localhost 127.0.0.1 ::1 [::1]].freeze
    RETRY_ANY_CODES = { 429 => %w[rate_limited recipient_rate_limited], 503 => %w[service_unavailable], 409 => %w[idempotency_conflict] }.freeze
    RETRY_SAFE_STATUSES = [500, 502, 503, 504].freeze
    IDEMPOTENCY_KEY = /\A[\x21-\x7e](?:[\x20-\x7e]{0,253}[\x21-\x7e])?\z/.freeze
    HEADER_NAME = /\A[!#$%&'*+\-.^_`|~0-9A-Za-z]+\z/.freeze
    RESERVED_HEADERS = %w[authorization content-type user-agent host content-length idempotency-key transfer-encoding connection].freeze
    # Seconds added to a long poll's wait so its answer has time to arrive.
    LONG_POLL_SLACK = 15

    OPTION_KEYS = %i[idempotency_key headers timeout max_retries query].freeze

    attr_reader :base_url, :max_retries, :open_timeout, :timeout, :max_pages

    def initialize(api_key: nil, base_url: nil, max_retries: DEFAULT_MAX_RETRIES, open_timeout: DEFAULT_OPEN_TIMEOUT,
                   timeout: DEFAULT_TIMEOUT, max_pages: DEFAULT_MAX_PAGES, transport: nil, sleeper: nil)
      key = api_key.nil? ? ENV["RAMPSEND_API_KEY"] : api_key
      raise ConfigurationError, "missing API key: pass api_key: or set RAMPSEND_API_KEY" if key.nil? || key.to_s.empty?
      raise ConfigurationError, "the API key has spaces, line breaks or other characters an API key never has" unless key.is_a?(String) && key.match?(/\A[\x21-\x7e]{1,512}\z/)

      @api_key = key.dup.freeze
      @base_url = self.class.validate_base_url(base_url || ENV["RAMPSEND_BASE_URL"] || DEFAULT_BASE_URL)
      @max_retries = Integer(max_retries).clamp(0, MAX_RETRIES_CAP)
      @open_timeout = Float(open_timeout)
      @timeout = Float(timeout)
      @max_pages = Integer(max_pages)
      @transport = transport || Transport::NetHTTP.new
      @sleeper = sleeper || ->(seconds) { sleep(seconds) }
    end

    def self.validate_base_url(url)
      uri = URI.parse(url.to_s)
      unless uri.is_a?(URI::HTTP) && uri.host && !uri.host.empty?
        raise ConfigurationError, "base_url must be an absolute https URL"
      end
      raise ConfigurationError, "base_url can't carry credentials" if uri.userinfo || url.to_s.include?("@")
      raise ConfigurationError, "base_url can't have a query or fragment" if uri.query || uri.fragment
      if uri.scheme != "https" && !(uri.scheme == "http" && LOCAL_HOSTS.include?(uri.host.downcase))
        raise ConfigurationError, "base_url must use https (http is allowed only for localhost)"
      end

      uri.to_s.chomp("/")
    end

    # Never shows the API key.
    def inspect
      "#<#{self.class.name} base_url=#{@base_url.inspect} api_key=[REDACTED]>"
    end
    alias to_s inspect

    def marshal_dump
      raise TypeError, "#{self.class.name} can't be serialized (it holds an API key)"
    end

    def encode_with(_coder)
      raise TypeError, "#{self.class.name} can't be serialized (it holds an API key)"
    end

    def instance_variables
      super - [:@api_key]
    end

    # Runs one operation. Generated resource methods call this; you normally don't.
    def request(op, path_args, params = {}, opts = {})
      params ||= {}
      opts ||= {}
      # A few bodies are JSON arrays (emails.batch.send, events.track_bulk); everything else is a Hash.
      unless params.is_a?(Hash) || (op.body? && params.is_a?(Array))
        raise ArgumentError, op.body? ? "params must be a Hash or an Array" : "params must be a Hash"
      end
      raise ArgumentError, "options must be a Hash" unless opts.is_a?(Hash)

      opts = opts.transform_keys(&:to_sym)
      allowed = OPTION_KEYS + op.header_params.keys
      unknown = opts.keys - allowed
      raise ArgumentError, "unknown option(s) #{unknown.join(', ')} (allowed: #{allowed.join(', ')})" unless unknown.empty?

      url = @base_url + build_path(op, path_args)
      query = {}
      body = nil
      if op.body?
        body = JSON.generate(params)
        if body.bytesize > MAX_BODY_BYTES
          raise PayloadTooLargeError.new("the request body is #{body.bytesize} bytes; the API takes at most #{MAX_BODY_BYTES}",
                                         code: "payload_too_large")
        end
        query = opts[:query] || {}
      else
        query = params
      end
      qs = encode_query(query, op.deep_object_params || [])
      uri = URI.parse(qs.empty? ? url : "#{url}?#{qs}")

      headers = build_headers(op, opts, body)
      retry_safe = op.retry_safe || headers.key?("Idempotency-Key")
      read_timeout = if opts[:timeout]
                       Float(opts[:timeout])
                     elsif op.long_poll
                       long_poll_timeout(op.long_poll, query)
                     else
                       @timeout
                     end
      retries = opts[:max_retries].nil? ? @max_retries : Integer(opts[:max_retries]).clamp(0, MAX_RETRIES_CAP)
      auth = headers.delete("Authorization")
      req = Transport::Request.build(authorization: auth, method: op.http_method, uri: uri, headers: headers, body: body,
                                   open_timeout: [@open_timeout, read_timeout].min, read_timeout: read_timeout,
                                   max_body_bytes: MAX_RESPONSE_BYTES)
      execute(op, req, retry_safe, retries, path_args, params, opts)
    end

    # An Enumerator::Lazy over every item of a paginated operation.
    def paginate(op, path_args, params = {}, opts = {})
      raise ArgumentError, "#{op.id} is not paginated" unless op.pagination

      first = request(op, path_args, params, opts)
      pages_from(op, path_args, params || {}, opts, first)
    end

    private

    def execute(op, req, retry_safe, max_retries, path_args, params, opts)
      attempt = 0
      loop do
        begin
          raw = @transport.call(req)
        rescue ConnectionError => e
          raise e unless retry_safe && attempt < max_retries

          @sleeper.call(backoff(attempt))
          attempt += 1
          next
        end

        status = raw.status.to_i
        headers = (raw.headers || {}).transform_keys { |k| k.to_s.downcase }
        if status >= 200 && status < 300
          return build_response(op, status, headers, raw.body, path_args, params, opts)
        end

        error = build_error(status, headers, raw.body)
        wait = retry_wait(error, retry_safe, attempt, max_retries)
        raise error if wait.nil?

        @sleeper.call(wait)
        attempt += 1
      end
    end

    # CONVENTIONS.md §6.6: only rate limits, service_unavailable and idempotency_conflict retry
    # for any call; internal_error and other 5xx only for retry-safe calls; quotas never.
    def retry_wait(error, retry_safe, attempt, max_retries)
      return nil if attempt >= max_retries
      return nil if error.is_a?(UnexpectedRedirectError)

      status = error.status
      by_code = RETRY_ANY_CODES.fetch(status, []).include?(error.code)
      by_safety = retry_safe && RETRY_SAFE_STATUSES.include?(status)
      return nil unless by_code || by_safety
      return nil if error.is_a?(RateLimitError) && error.quota_exceeded?

      # A Retry-After that is present but can't be read counts as too long (abuse control).
      raw_retry_after = error.headers && error.headers["retry-after"]
      return nil if error.retry_after.nil? && raw_retry_after && !raw_retry_after.to_s.strip.empty?

      if error.retry_after
        return nil if error.retry_after > MAX_RETRY_AFTER

        return [error.retry_after, 0].max
      end
      backoff(attempt)
    end

    # Exponential backoff with full jitter.
    def backoff(attempt)
      rand * [BACKOFF_CAP, BACKOFF_BASE * (2**attempt)].min
    end

    def build_path(op, path_args)
      args = Array(path_args)
      unless args.length == op.path_params.length
        raise ArgumentError, "#{op.id} takes #{op.path_params.length} id argument(s), got #{args.length}"
      end

      i = -1
      op.path.gsub(/\{([^}]+)\}/) do
        i += 1
        value = args[i]
        name = op.path_params[i]
        unless value.is_a?(String) || value.is_a?(Integer) || value.is_a?(Symbol)
          raise ArgumentError, "#{name} must be a String or Integer"
        end

        s = value.to_s
        raise ArgumentError, "#{name} can't be empty" if s.empty?
        raise ArgumentError, "#{name} can't be \".\" or \"..\"" if s == "." || s == ".."
        raise ArgumentError, "#{name} has control characters" if s.match?(/[\x00-\x1f\x7f]/)

        ERB::Util.url_encode(s)
      end
    end

    # Arrays repeat the name (to=a&to=b); deepObject parameters (a Hash) become name[key]=value.
    def encode_query(query, deep_object = [])
      raise ArgumentError, "query must be a Hash" unless query.is_a?(Hash)

      pairs = []
      query.each do |k, v|
        next if v.nil?

        if v.is_a?(Hash)
          raise ArgumentError, "query parameter #{k} can't be a Hash" unless deep_object.include?(k.to_s)

          v.each do |sub, sv|
            next if sv.nil?
            raise ArgumentError, "query parameter #{k}[#{sub}] must be a plain value" if sv.is_a?(Hash) || sv.is_a?(Array)

            pairs << ["#{k}[#{sub}]", query_value(sv)]
          end
          next
        end

        (v.is_a?(Array) ? v : [v]).each do |item|
          raise ArgumentError, "query parameter #{k} can't be a Hash" if item.is_a?(Hash)

          pairs << [k.to_s, query_value(item)]
        end
      end
      URI.encode_www_form(pairs)
    end

    def query_value(v)
      case v
      when Time then v.utc.iso8601
      when DateTime then v.to_time.utc.iso8601
      when Date then v.iso8601
      else v.to_s
      end
    end

    def build_headers(op, opts, body)
      headers = {
        "Authorization" => "Bearer #{@api_key}",
        "Accept" => op.text ? "text/csv, application/json;q=0.5" : "application/json",
        "User-Agent" => "rampsend-ruby/#{VERSION}"
      }
      headers["Content-Type"] = "application/json" if body

      (opts[:headers] || {}).each do |name, value|
        n = name.to_s
        v = value.to_s
        raise ArgumentError, "invalid header name #{n.inspect}" unless n.match?(HEADER_NAME)
        raise ArgumentError, "header #{n} can't contain line breaks" if v.match?(/[\r\n\x00]/)
        raise ArgumentError, "header #{n} can't be set here" if RESERVED_HEADERS.include?(n.downcase)

        headers.delete_if { |k, _| k.casecmp?(n) }
        headers[n] = v
      end

      op.header_params.each do |opt_key, header_name|
        value = opts[opt_key]
        next if value.nil?

        v = value.to_s
        raise ArgumentError, "#{opt_key} can't contain line breaks" if v.match?(/[\r\n\x00]/)

        headers[header_name] = v
      end

      if op.idempotency_key
        key = opts[:idempotency_key]&.to_s || SecureRandom.uuid
        unless key.match?(IDEMPOTENCY_KEY) && !key.start_with?("flow:")
          raise ArgumentError, "idempotency_key must be 1-255 printable ASCII characters, not starting with \"flow:\""
        end

        headers["Idempotency-Key"] = key
      elsif opts[:idempotency_key]
        raise ArgumentError, "#{op.id} doesn't take an idempotency key"
      end
      headers
    end

    def parse_json(body)
      return nil if body.nil? || body.empty?

      IndifferentHash.deep(JSON.parse(body))
    rescue JSON::ParserError
      nil
    end

    # A long poll holds the request open while it waits: allow the wait asked for + 15 s.
    def long_poll_timeout(long_poll, query)
      wait = long_poll[:default].to_i
      raw = query.is_a?(Hash) ? (query[long_poll[:param].to_sym] || query[long_poll[:param].to_s]) : nil
      wait = raw.to_i if raw.is_a?(Integer) || (raw.is_a?(String) && raw.match?(/\A-?\d+\z/))
      max = long_poll[:max].to_i
      wait = [wait, max].min if max.positive?
      Float([wait, 0].max + LONG_POLL_SLACK)
    end

    def build_response(op, status, headers, body, path_args, params, opts)
      # Text operations (CSV downloads) answer with the text as it came; errors are still JSON.
      return (body || +"").dup.force_encoding(Encoding::UTF_8) if op.text

      data = parse_json(body)
      if data.nil? && body && !body.strip.empty?
        raise APIError.new("the API answered with something that isn't JSON", status: status, code: "invalid_response",
                                                                                request_id: headers["x-request-id"], headers: headers)
      end
      pager = nil
      if op.pagination
        pager = ->(first) { pages_from(op, path_args, params || {}, opts, first) }
      end
      Response.new(status: status, headers: headers, data: data, pager: pager)
    end

    def pages_from(op, path_args, params, opts, first)
      pag = op.pagination
      client = self
      Enumerator.new do |y|
        page = first
        current = params.transform_keys(&:to_s)
        pages = 1
        seen = {}
        loop do
          items = page[pag[:items_field]] || []
          items.each { |item| y << item }
          # An empty page ends the walk, whatever the page says about more.
          break if items.empty?
          nxt = client.__send__(:next_params, pag, page, items, current)
          break if nxt.nil?

          marker = nxt[pag[:param]].to_s
          break if seen[marker]

          seen[marker] = true
          raise PaginationLimitError, "stopped after #{client.max_pages} pages" if pages >= client.max_pages

          current = nxt
          page = client.request(op, path_args, current, opts)
          pages += 1
        end
      end.lazy
    end

    def next_params(pag, page, items, current)
      param = pag[:param]
      case pag[:style]
      when "cursor", "after"
        cursor = page[pag[:next_field] || "next_cursor"]
        return nil if cursor.nil? || cursor.to_s.empty?

        current.merge(param => cursor)
      when "page"
        return nil unless page[pag[:next_field] || "has_more"] == true

        number = (page["page"] || current[param] || 1).to_i
        current.merge(param => number + 1)
      end
    end

    def build_error(status, headers, body)
      data = parse_json(body)
      problem = data.is_a?(Hash) ? data : {}
      code = problem["code"]
      title = problem["title"] || problem["error"]
      detail = problem["detail"]
      detail = nil if detail == title
      request_id = headers["x-request-id"] || problem["instance"]
      klass = error_class(status, code)
      title = "Redirect refused (the API never redirects)" if klass == UnexpectedRedirectError
      klass.new(status: status, code: code, title: title.is_a?(String) ? title : nil,
                detail: detail.is_a?(String) ? detail : nil, request_id: request_id,
                retry_after: parse_retry_after(headers["retry-after"]), body: data, headers: headers)
    end

    def error_class(status, code)
      case status
      when 300..399 then UnexpectedRedirectError
      when 400, 415, 422 then ValidationError
      when 401 then AuthenticationError
      when 402 then PaymentRequiredError
      when 403 then PermissionError
      when 404 then NotFoundError
      when 409 then code == "confirm_required" ? ConfirmationRequiredError : ConflictError
      when 413 then PayloadTooLargeError
      when 429 then RateLimitError
      when 500..599 then ServerError
      else APIError
      end
    end

    def parse_retry_after(value)
      return nil if value.nil? || value.to_s.strip.empty?

      v = value.to_s.strip
      return v.to_i if v.match?(/\A\d+\z/)

      (Time.httpdate(v) - Time.now).ceil
    rescue ArgumentError
      nil
    end
  end
end
