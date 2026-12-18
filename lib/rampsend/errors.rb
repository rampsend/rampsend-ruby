# frozen_string_literal: true

module Rampsend
  # Base class of every error this library raises (RampsendError in the shared conventions).
  # #code is the API's stable code, or network_error / timeout / invalid_response for
  # failures on this side.
  class Error < StandardError
    def status
      nil
    end

    def code
      nil
    end

    def request_id
      nil
    end

    def retry_after
      nil
    end

    def errors
      []
    end
  end

  RampsendError = Error

  # The client is set up wrong (missing or malformed API key, bad base URL, bad option).
  class ConfigurationError < Error; end

  # The request never got an answer: DNS, TCP, TLS or a dropped connection.
  class ConnectionError < Error
    def code
      "network_error"
    end
  end

  # The request timed out.
  class TimeoutError < ConnectionError
    def code
      "timeout"
    end
  end

  # Auto-pagination stopped at its page limit (see Client#max_pages).
  class PaginationLimitError < Error; end

  # A webhook failed verification. The message never contains the secret.
  class WebhookVerificationError < Error; end

  # The webhook secret itself is missing or invalid (a configuration problem, not a bad delivery).
  class WebhookSecretError < WebhookVerificationError; end

  # The API answered with an error (RFC 9457 problem details).
  class APIError < Error
    attr_reader :status, :code, :title, :detail, :request_id, :retry_after, :body, :headers

    # Field-level problems: [{ "pointer" => "/to", "detail" => "..." }, ...] when the API names them.
    def errors
      list = body.is_a?(Hash) ? body["errors"] : nil
      list.is_a?(Array) ? list : []
    end

    def initialize(message = nil, status: nil, code: nil, title: nil, detail: nil, request_id: nil, retry_after: nil, body: nil, headers: {})
      @status = status
      @code = code
      @title = title
      @detail = detail
      @request_id = request_id
      @retry_after = retry_after
      @body = body
      @headers = headers
      super(message || self.class.default_message(status, code, title, detail, request_id))
    end

    def self.default_message(status, code, title, detail, request_id)
      head = [title, detail].compact.reject(&:empty?).uniq.join(": ")
      head = "Request failed" if head.empty?
      extra = []
      extra << "status #{status}" if status
      extra << "code #{code}" if code
      extra << "request #{request_id}" if request_id
      extra.empty? ? head : "#{head} (#{extra.join(', ')})"
    end
  end

  # 400, 413, 415 and 422: the request was not valid.
  class ValidationError < APIError; end
  # 401: the API key is missing, wrong or revoked.
  class AuthenticationError < APIError; end
  # 402: the allowance or credits ran out.
  class PaymentRequiredError < APIError; end
  # 403: the key, role or plan doesn't allow this.
  class PermissionError < APIError; end
  # 404
  class NotFoundError < APIError; end
  # 409: the request conflicts with the current state.
  class ConflictError < APIError; end

  # 409 confirm_required: nothing happened yet. Show #summary to a person and, only after they
  # agree, repeat the same call with confirm_token in the params. This library never confirms
  # on anyone's behalf.
  class ConfirmationRequiredError < ConflictError
    def confirm_token
      body.is_a?(Hash) ? body["confirm_token"] : nil
    end

    def summary
      body.is_a?(Hash) ? body["summary"] : nil
    end
  end

  # 413 (also raised before sending when a body is over the API's 4,000,000-byte limit).
  class PayloadTooLargeError < ValidationError; end

  # 429: slow down (rate limit) or a limit was reached (quota). Quota errors are never retried.
  class RateLimitError < APIError
    QUOTA_CODES = %w[
      daily_limit_reached plan_limit_reached trial_limit_reached agent_subscribe_limit
      scheduled_limit_reached scheduled_storage_limit_reached upload_limit_reached fetch_limit_reached
    ].freeze

    def quota_exceeded?
      QUOTA_CODES.include?(code)
    end
  end

  # 5xx
  class ServerError < APIError; end

  # A 3xx answer. Redirects are never followed, so credentials never go to another address.
  class UnexpectedRedirectError < APIError; end
end
