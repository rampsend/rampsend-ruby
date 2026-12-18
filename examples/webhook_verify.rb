# frozen_string_literal: true

# A plain Rack endpoint that verifies Rampsend webhooks.
#   RAMPSEND_WEBHOOK_SECRET=whsec_... rackup examples/webhook_verify.rb  (with this file as config.ru)
require "rampsend"

SECRET = ENV.fetch("RAMPSEND_WEBHOOK_SECRET")

run lambda { |env|
  payload = env["rack.input"].read(1_048_576).to_s # the raw body, at most 1 MB
  begin
    event = Rampsend::Webhook.verify(payload: payload, headers: env, secret: SECRET)
  rescue Rampsend::WebhookVerificationError
    next [400, { "content-type" => "text/plain" }, ["invalid signature"]]
  end
  warn "#{event[:type]} #{env['HTTP_WEBHOOK_ID']}" # store the id to skip duplicates
  [200, { "content-type" => "text/plain" }, ["ok"]]
}
