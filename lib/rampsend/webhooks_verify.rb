# frozen_string_literal: true

module Rampsend
  module Resources
    # Hand-written addition to the generated webhooks resource.
    class Webhooks
      # Verifies one delivery locally (no request is made) and returns the parsed event, or raises
      # WebhookVerificationError. Pass the raw body String exactly as received.
      #
      #   event = client.webhooks.verify(request.raw_post, request.headers, ENV["RAMPSEND_WEBHOOK_SECRET"])
      def verify(payload, headers, secret, tolerance: Rampsend::Webhook::DEFAULT_TOLERANCE)
        Rampsend::Webhook.verify(payload: payload, headers: headers, secret: secret, tolerance: tolerance)
      end
    end
  end
end
