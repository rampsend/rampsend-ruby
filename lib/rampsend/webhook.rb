# frozen_string_literal: true


require "json"
require "openssl"

module Rampsend
  # Verifies webhook deliveries (Standard Webhooks signing).
  #
  #   event = Rampsend::Webhook.verify(payload: request.raw_post, headers: request.headers,
  #                                    secret: ENV["RAMPSEND_WEBHOOK_SECRET"])
  #
  # Pass the raw body exactly as received: parsing and re-encoding JSON changes the bytes.
  module Webhook
    SECRET_PREFIX = "whsec_"
    DEFAULT_TOLERANCE = 300
    # Payloads larger than this are refused before any work (the API's deliveries are far smaller).
    MAX_PAYLOAD_BYTES = 5 * 1024 * 1024
    # Signing keys are 32 bytes; anything under 16 is not a real secret.
    MIN_KEY_BYTES = 16

    module_function

    # Returns the parsed event, or raises WebhookVerificationError.
    def verify(payload:, headers:, secret:, tolerance: DEFAULT_TOLERANCE, now: nil)
      raise WebhookVerificationError, "payload must be the raw request body (a String), not parsed JSON" unless payload.is_a?(String)
      raise WebhookVerificationError, "payload is too large" if payload.bytesize > MAX_PAYLOAD_BYTES

      key = secret_key(secret)
      h = normalize_headers(headers)
      id = h["webhook-id"]
      raise WebhookVerificationError, "missing webhook-id header" if id.nil? || id.empty?

      timestamp = h["webhook-timestamp"]
      signatures = []
      if h["webhook-signature"]
        h["webhook-signature"].split(" ").each do |part|
          version, sig = part.split(",", 2)
          signatures << sig if version == "v1" && sig && !sig.empty?
        end
      end
      if h["rampsend-signature"]
        h["rampsend-signature"].split(",").each do |part|
          k, v = part.strip.split("=", 2)
          next if v.nil? || v.empty?

          if k == "t"
            raise WebhookVerificationError, "timestamps don't match" if timestamp && timestamp != v

            timestamp = v
          elsif k == "v1"
            signatures << v
          end
        end
      end
      raise WebhookVerificationError, "missing signature" if signatures.empty?
      raise WebhookVerificationError, "missing or invalid timestamp" unless timestamp&.match?(/\A\d{1,12}\z/)

      ts = timestamp.to_i
      current = (now || Time.now).to_i
      raise WebhookVerificationError, "timestamp is outside the allowed tolerance" if (current - ts).abs > tolerance

      expected = compute(key, id, ts, payload)
      ok = signatures.any? { |sig| sig.bytesize == expected.bytesize && OpenSSL.fixed_length_secure_compare(sig, expected) }
      raise WebhookVerificationError, "no matching signature" unless ok

      IndifferentHash.deep(JSON.parse(payload))
    rescue JSON::ParserError
      raise WebhookVerificationError, "payload is not valid JSON"
    end

    # Signs a payload the way Rampsend does: handy for your own tests.
    def sign(payload:, secret:, id:, timestamp: Time.now.to_i)
      sig = compute(secret_key(secret), id, timestamp.to_i, payload)
      {
        "webhook-id" => id,
        "webhook-timestamp" => timestamp.to_i.to_s,
        "webhook-signature" => "v1,#{sig}",
        "rampsend-signature" => "t=#{timestamp.to_i},v1=#{sig}"
      }
    end

    def compute(key, id, timestamp, payload)
      [OpenSSL::HMAC.digest("SHA256", key, "#{id}.#{timestamp}.#{payload}")].pack("m0")
    end

    def secret_key(secret)
      raise WebhookSecretError, "webhook secret is missing" if secret.nil? || secret.to_s.empty?

      raw = secret.to_s
      raw = raw[SECRET_PREFIX.length..] if raw.start_with?(SECRET_PREFIX)
      begin
        key = raw.unpack1("m0")
      rescue ArgumentError
        raise WebhookSecretError, "webhook secret is not valid"
      end
      raise WebhookSecretError, "webhook secret is not valid" if key.nil? || key.bytesize < MIN_KEY_BYTES

      key
    end

    # Accepts a Hash (any case), Rack env style keys (HTTP_WEBHOOK_ID) or a Rails headers object.
    def normalize_headers(headers)
      out = {}
      pairs = if headers.respond_to?(:each_pair) then headers.each_pair
              elsif headers.respond_to?(:each) then headers.each
              else raise ArgumentError, "headers must be a Hash"
              end
      pairs.each do |k, v|
        next unless v.is_a?(String) || v.is_a?(Array)

        name = k.to_s
        name = name.sub(/\AHTTP_/, "") if name.start_with?("HTTP_")
        name = name.downcase.tr("_", "-")
        out[name] = Array(v).join(" ")
      end
      out
    end

    private_class_method :compute, :secret_key, :normalize_headers
  end
end
