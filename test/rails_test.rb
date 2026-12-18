# frozen_string_literal: true

require "test_helper"
require "mail"
require "rampsend/rails"

class RailsDeliveryTest < Minitest::Test
  include ClientHelpers

  def build_mail
    Mail.new do
      from    "Acme Billing <billing@acme.test>"
      to      ["ada@example.com", "Bob Smith <bob@example.com>"]
      cc      "cc@example.com"
      bcc     "hidden@example.com"
      reply_to "help@acme.test"
      subject "Your receipt"
      header["X-Rampsend-Tags"] = "kind=receipt, plan=pro"
      header["X-Custom"] = "yes"
      text_part { body "Plain body" }
      html_part do
        content_type "text/html; charset=UTF-8"
        body "<p>HTML body</p>"
      end
      add_file filename: "r.txt", content: "file-bytes"
    end
  end

  def test_build_params
    p = Rampsend::Rails::DeliveryMethod.build_params(build_mail)
    assert_equal "Acme Billing <billing@acme.test>", p[:from]
    assert_equal ["ada@example.com", "Bob Smith <bob@example.com>"], p[:to]
    assert_equal ["cc@example.com"], p[:cc]
    assert_equal ["hidden@example.com"], p[:bcc]
    assert_equal ["help@acme.test"], p[:reply_to]
    assert_equal "Your receipt", p[:subject]
    assert_equal "<p>HTML body</p>", p[:html]
    assert_equal "Plain body", p[:text]
    assert_equal({ "kind" => "receipt", "plan" => "pro" }, p[:tags])
    assert_equal "yes", p[:headers]["X-Custom"]
    refute p[:headers].key?("X-Rampsend-Tags")
    att = p[:attachments].first
    assert_equal "r.txt", att[:filename]
    assert_equal "file-bytes", att[:content].unpack1("m0")
  end

  def test_single_part_html
    m = Mail.new { from "a@x.test"; to "b@y.test"; subject "s"; content_type "text/html"; body "<b>hi</b>" }
    p = Rampsend::Rails::DeliveryMethod.build_params(m)
    assert_equal "<b>hi</b>", p[:html]
    assert_nil p[:text]
  end

  def test_deliver_uses_client_with_random_idempotency_key
    c = client([200, { "id" => "em_7" }])
    dm = Rampsend::Rails::DeliveryMethod.new(client: c)
    mail = build_mail
    mail.message_id = "<abc@acme.test>"
    res = dm.deliver!(mail)
    assert_equal "em_7", res["id"]
    req = @transport.requests.first
    # A fresh UUID, never derived from the message (CONVENTIONS.md §6.7).
    assert_match(/\A\h{8}-\h{4}-4\h{3}-\h{4}-\h{12}\z/, req.headers["Idempotency-Key"])
    refute_includes req.headers["Idempotency-Key"], "abc"
    assert_equal "Your receipt", JSON.parse(req.body)["subject"]
    assert_equal "em_7", mail.header["X-Rampsend-Email-Id"].value
    refute_includes dm.inspect, "secret"
  end

  def test_explicit_idempotency_header
    c = client([200, { "id" => "em_8" }])
    mail = build_mail
    mail.header["X-Rampsend-Idempotency-Key"] = "order-1"
    Rampsend::Rails::DeliveryMethod.new(client: c).deliver!(mail)
    assert_equal "order-1", @transport.requests.first.headers["Idempotency-Key"]
    refute JSON.parse(@transport.requests.first.body).fetch("headers", {}).key?("X-Rampsend-Idempotency-Key")
  end
end

class WebhookConcernTest < Minitest::Test
  class FakeController
    def self.before_action(name)
      (@callbacks ||= []) << name
    end

    def self.callbacks
      @callbacks
    end

    Request = Struct.new(:raw_post, :headers)
    attr_reader :status
    attr_accessor :request

    def head(status)
      @status = status
    end

    include Rampsend::Rails::WebhookVerification

    def rampsend_webhook_secret
      "whsec_#{['s' * 32].pack("m0")}"
    end
  end

  def run_with(body, headers)
    ctl = FakeController.new
    ctl.request = FakeController::Request.new(body, headers)
    ctl.__send__(:verify_rampsend_webhook)
    ctl
  end

  def test_registers_before_action
    assert_includes FakeController.callbacks, :verify_rampsend_webhook
  end

  def test_valid_and_invalid
    body = '{"type":"x"}'
    h = Rampsend::Webhook.sign(payload: body, secret: FakeController.new.__send__(:rampsend_webhook_secret), id: "evt_1")
    ok = run_with(body, h)
    assert_nil ok.status
    assert_equal "x", ok.rampsend_webhook_event["type"]
    bad = run_with('{"type":"y"}', h)
    assert_equal :bad_request, bad.status
    assert_nil bad.rampsend_webhook_event
  end

  def test_misconfigured_secret_answers_500
    ctl = FakeController.new
    ctl.define_singleton_method(:rampsend_webhook_secret) { "whsec_AA==" }
    ctl.request = FakeController::Request.new("{}", { "webhook-id" => "evt_1", "webhook-timestamp" => Time.now.to_i.to_s, "webhook-signature" => "v1,abc" })
    ctl.__send__(:verify_rampsend_webhook)
    assert_equal :internal_server_error, ctl.status
  end
end
