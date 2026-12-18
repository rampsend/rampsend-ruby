# frozen_string_literal: true

require "test_helper"

# Checks for the rules in sdks/CONVENTIONS.md that the other test files don't already cover.
class ConventionsTest < Minitest::Test
  include ClientHelpers

  # §11 query encoding: arrays repeat the name, deepObject Hashes become name[key]=value.
  def test_query_arrays_repeat_and_deep_object
    c = client([200, { "data" => [] }])
    c.emails.list(to: %w[a@x.test b@x.test], tag: { "plan" => "pro", "src" => "a b" })
    assert_equal "to=a%40x.test&to=b%40x.test&tag%5Bplan%5D=pro&tag%5Bsrc%5D=a+b", @transport.requests.first.uri.query
    assert_equal "to=a@x.test&to=b@x.test&tag[plan]=pro&tag[src]=a b", URI.decode_www_form(@transport.requests.first.uri.query).map { |k, v| "#{k}=#{v}" }.join("&")
  end

  def test_hash_refused_for_plain_query_params
    c = client
    assert_raises(ArgumentError) { c.emails.list(status: { "a" => "b" }) }
    assert_raises(ArgumentError) { c.emails.list(tag: { "a" => { "b" => "c" } }) }
    assert_empty @transport.requests
  end

  # §5 defaults.
  def test_client_defaults
    c = Rampsend::Client.new(api_key: "rs_test_x")
    assert_equal 30.0, c.timeout
    assert_equal 2, c.max_retries
    assert_equal "https://app.rampsend.com/api/v1", c.base_url
    assert_equal 5, Rampsend::Client.new(api_key: "rs_test_x", max_retries: 99).max_retries
  end

  def test_base_url_from_environment
    old = ENV["RAMPSEND_BASE_URL"]
    ENV["RAMPSEND_BASE_URL"] = "http://localhost:4010/api/v1"
    assert_equal "http://localhost:4010/api/v1", Rampsend::Client.new(api_key: "rs_test_x").base_url
    ENV["RAMPSEND_BASE_URL"] = "http://evil.test/api/v1"
    assert_raises(Rampsend::ConfigurationError) { Rampsend::Client.new(api_key: "rs_test_x") }
  ensure
    old ? ENV["RAMPSEND_BASE_URL"] = old : ENV.delete("RAMPSEND_BASE_URL")
  end

  def test_per_call_max_retries_and_timeout
    c = client(problem(429, "rate_limited"), problem(429, "rate_limited"), [200, {}])
    assert_raises(Rampsend::RateLimitError) { c.account.get({}, max_retries: 0) }
    assert_equal 1, @transport.requests.size
    c2 = client([200, {}])
    c2.account.get({}, timeout: 5)
    assert_equal 5.0, @transport.requests.first.read_timeout
  end

  # §6.9: bodies over the API's limit never leave the machine.
  def test_oversized_body_refused_before_sending
    c = client
    e = assert_raises(Rampsend::PayloadTooLargeError) { c.emails.send(from: "a@x.test", to: "b@x.test", subject: "s", html: "x" * 4_000_001) }
    assert_kind_of Rampsend::ValidationError, e
    assert_equal "payload_too_large", e.code
    assert_empty @transport.requests
  end

  # §4 error shape.
  def test_error_classes_and_fields
    assert_same Rampsend::Error, Rampsend::RampsendError
    {
      400 => Rampsend::ValidationError, 401 => Rampsend::AuthenticationError, 403 => Rampsend::PermissionError,
      404 => Rampsend::NotFoundError, 409 => Rampsend::ConflictError, 413 => Rampsend::ValidationError,
      415 => Rampsend::ValidationError, 422 => Rampsend::ValidationError, 429 => Rampsend::RateLimitError,
      500 => Rampsend::ServerError
    }.each do |status, klass|
      c = client(problem(status, "x_code", "errors" => [{ "pointer" => "/to", "detail" => "bad" }]), max_retries: 0)
      e = assert_raises(klass) { c.lists.create({}) }
      assert_kind_of Rampsend::RampsendError, e
      assert_equal status, e.status
      assert_equal [{ "pointer" => "/to", "detail" => "bad" }], e.errors
    end
  end

  def test_client_side_error_codes
    c = client(Rampsend::ConnectionError.new("connection failed"), max_retries: 0)
    assert_equal "network_error", assert_raises(Rampsend::ConnectionError) { c.lists.create({}) }.code
    c = client(Rampsend::TimeoutError.new("timed out"), max_retries: 0)
    assert_equal "timeout", assert_raises(Rampsend::TimeoutError) { c.lists.create({}) }.code
    c = client([200, "<html>not json</html>"])
    e = assert_raises(Rampsend::APIError) { c.account.get }
    assert_equal "invalid_response", e.code
  end

  def test_internal_error_only_retried_when_retry_safe
    c = client(problem(500, "internal_error"), [200, {}])
    assert_raises(Rampsend::ServerError) { c.lists.create({}) }
    assert_equal 1, @transport.requests.size
    c = client(problem(500, "internal_error"), [200, {}])
    c.account.get
    assert_equal 2, @transport.requests.size
  end

  # §6.8: a two-step answer is handed back; the confirm call is the caller's own second call.
  def test_two_step_confirm_is_an_explicit_second_call
    c = client([409, { "code" => "confirm_required", "confirm_token" => "ct_1", "summary" => "Remove suppression" }], [200, {}])
    e = assert_raises(Rampsend::ConfirmationRequiredError) { c.suppressions.remove("a@x.test") }
    assert_equal 1, @transport.requests.size
    c.suppressions.remove("a@x.test", confirm_token: e.confirm_token)
    assert_equal "confirm_token=ct_1", @transport.requests.last.uri.query
  end

  # §8.
  def test_versions
    assert_equal "0.1.0", Rampsend::VERSION
    manifest = JSON.parse(File.read(File.expand_path("../spec/manifest.json", __dir__), encoding: "UTF-8"))
    assert_equal manifest["api_version"], Rampsend::API_VERSION
  end

  # §3: `send` shadows Object#send on resources, so the client itself must never rely on it.
  def test_send_shadowing_is_safe
    c = client([200, { "id" => "em_1" }])
    assert_equal "em_1", c.emails.send(from: "a@x.test", to: "b@x.test", subject: "s", text: "t")["id"]
    Dir[File.expand_path("../lib/**/*.rb", __dir__)].each do |f|
      refute_match(/(?<![_.a-z])\.send\(:/, File.read(f, encoding: "UTF-8"), "#{f} calls Object#send; use __send__ / public_send")
    end
  end
end
