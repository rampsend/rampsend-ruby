# frozen_string_literal: true

require "test_helper"


class WebhookTest < Minitest::Test
  SECRET = "whsec_#{['k' * 32].pack("m0")}".freeze
  OTHER = "whsec_#{['o' * 32].pack("m0")}".freeze
  BODY = '{"type":"email.delivered","data":{"id":"em_1"}}'
  NOW = 1_800_000_000

  # Same construction as the server: HMAC-SHA256 over "<id>.<ts>.<body>", base64.
  def sig(secret, id, ts, body)
    key = secret.delete_prefix("whsec_").unpack1("m0")
    [OpenSSL::HMAC.digest("SHA256", key, "#{id}.#{ts}.#{body}")].pack("m0")
  end

  def headers(secret: SECRET, ts: NOW, body: BODY)
    { "webhook-id" => "evt_1", "webhook-timestamp" => ts.to_s, "webhook-signature" => "v1,#{sig(secret, 'evt_1', ts, body)}" }
  end

  def verify(h, body: BODY, secret: SECRET)
    Rampsend::Webhook.verify(payload: body, headers: h, secret: secret, now: Time.at(NOW))
  end

  def test_valid
    event = verify(headers)
    assert_equal "email.delivered", event[:type]
    assert_equal "em_1", event.dig(:data, :id)
  end

  def test_secret_without_prefix
    assert verify(headers, secret: SECRET.delete_prefix("whsec_"))
  end

  def test_tampered_body
    assert_raises(Rampsend::WebhookVerificationError) { verify(headers, body: BODY.sub("em_1", "em_2")) }
  end

  def test_wrong_secret
    assert_raises(Rampsend::WebhookVerificationError) { verify(headers(secret: OTHER)) }
  end

  def test_old_and_future_timestamps
    assert_raises(Rampsend::WebhookVerificationError) { verify(headers(ts: NOW - 301)) }
    assert_raises(Rampsend::WebhookVerificationError) { verify(headers(ts: NOW + 301)) }
    assert verify(headers(ts: NOW - 300))
  end

  def test_multiple_signatures
    h = headers
    h["webhook-signature"] = "v1,#{sig(OTHER, 'evt_1', NOW, BODY)} v2,abc #{h['webhook-signature']}"
    assert verify(h)
  end

  def test_rampsend_signature_form
    h = { "Webhook-Id" => "evt_1", "Rampsend-Signature" => "t=#{NOW},v1=#{sig(OTHER, 'evt_1', NOW, BODY)},v1=#{sig(SECRET, 'evt_1', NOW, BODY)}" }
    assert verify(h)
  end

  def test_rampsend_signature_timestamp_mismatch
    h = headers
    h["rampsend-signature"] = "t=#{NOW + 1},v1=#{sig(SECRET, 'evt_1', NOW + 1, BODY)}"
    assert_raises(Rampsend::WebhookVerificationError) { verify(h) }
  end

  def test_rack_env_headers
    h = headers
    env = { "HTTP_WEBHOOK_ID" => h["webhook-id"], "HTTP_WEBHOOK_TIMESTAMP" => h["webhook-timestamp"], "HTTP_WEBHOOK_SIGNATURE" => h["webhook-signature"], "rack.input" => Object.new }
    assert verify(env)
  end

  def test_missing_parts
    assert_raises(Rampsend::WebhookVerificationError) { verify(headers.except("webhook-signature")) }
    assert_raises(Rampsend::WebhookVerificationError) { verify(headers.except("webhook-id")) }
    assert_raises(Rampsend::WebhookVerificationError) { verify(headers.merge("webhook-timestamp" => "abc")) }
    assert_raises(Rampsend::WebhookVerificationError) { verify(headers.merge("webhook-signature" => "v1,")) }
  end

  def test_payload_must_be_raw_string
    assert_raises(Rampsend::WebhookVerificationError) { Rampsend::Webhook.verify(payload: JSON.parse(BODY), headers: headers, secret: SECRET) }
  end

  def test_bad_secret_message_does_not_echo_secret
    e = assert_raises(Rampsend::WebhookSecretError) { verify(headers, secret: "whsec_not base64!!") }
    refute_includes e.message, "not base64"
    assert_kind_of Rampsend::WebhookVerificationError, e
    assert_raises(Rampsend::WebhookSecretError) { verify(headers, secret: "") }
  end

  def test_short_secret_refused
    short = "whsec_#{['k' * 15].pack("m0")}"
    assert_raises(Rampsend::WebhookSecretError) { verify(headers(secret: short), secret: short) }
    assert_raises(Rampsend::WebhookSecretError) { verify(headers, secret: "whsec_AA==") }
  end

  def test_oversized_payload_refused
    big = "x" * (5 * 1024 * 1024 + 1)
    e = assert_raises(Rampsend::WebhookVerificationError) { verify(headers(body: big), body: big) }
    assert_match(/too large/, e.message)
  end

  def test_sign_round_trip
    h = Rampsend::Webhook.sign(payload: BODY, secret: SECRET, id: "evt_9", timestamp: NOW)
    assert verify(h)
    assert verify(h.slice("webhook-id", "rampsend-signature"))
  end
end
