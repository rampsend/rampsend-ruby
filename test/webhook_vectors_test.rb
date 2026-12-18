# frozen_string_literal: true

require "test_helper"

# The published Standard Webhooks test vector, plus the conventions' tolerance and refusal rules.
class WebhookVectorsTest < Minitest::Test
  SECRET = "whsec_MfKQ9r8GKYqrTwjUPD8ILPZIo2LaLaSw"
  ID = "msg_p5jXN8AQM9LWM0D4loKWxJek"
  TS = 1_614_265_330
  PAYLOAD = '{"test": 2432232314}'
  SIG = "v1,g0hM9SsE+OTPJTGt/tmIKtSyZlE3uFJELVlNIOLJ1OE="

  def headers(sig = SIG, ts = TS)
    { "webhook-id" => ID, "webhook-timestamp" => ts.to_s, "webhook-signature" => sig }
  end

  def verify(h = headers, now: TS, payload: PAYLOAD)
    Rampsend::Webhook.verify(payload: payload, headers: h, secret: SECRET, now: Time.at(now))
  end

  def test_published_vector
    assert_equal 2_432_232_314, verify["test"]
  end

  def test_client_webhooks_verify
    c = Rampsend::Client.new(api_key: "rs_test_x", transport: FakeTransport.new)
    assert_raises(Rampsend::WebhookVerificationError) { c.webhooks.verify(PAYLOAD, headers, SECRET) } # real clock: too old
    event = Rampsend::Webhook.verify(payload: PAYLOAD, headers: headers, secret: SECRET, now: Time.at(TS))
    assert_equal 2_432_232_314, event["test"]
    assert_respond_to c.webhooks, :verify
  end

  def test_tolerance_both_directions
    assert verify(now: TS + 300)
    assert verify(now: TS - 300)
    assert_raises(Rampsend::WebhookVerificationError) { verify(now: TS + 301) }
    assert_raises(Rampsend::WebhookVerificationError) { verify(now: TS - 301) }
  end

  def test_multiple_signatures_any_match
    assert verify(headers("v1,Zm9v #{SIG} v1,YmFy"))
  end

  def test_non_v1_only_refused
    assert_raises(Rampsend::WebhookVerificationError) { verify(headers(SIG.sub("v1,", "v2,"))) }
  end

  def test_parsed_payload_refused
    assert_raises(Rampsend::WebhookVerificationError) { verify(payload: JSON.parse(PAYLOAD)) }
  end

  def test_tampered_and_wrong_secret
    assert_raises(Rampsend::WebhookVerificationError) { verify(payload: '{"test": 2432232315}') }
    e = assert_raises(Rampsend::WebhookVerificationError) do
      Rampsend::Webhook.verify(payload: PAYLOAD, headers: headers, secret: "whsec_#{['x' * 24].pack('m0')}", now: Time.at(TS))
    end
    refute_includes e.message, "MfKQ9"
  end
end
