# frozen_string_literal: true

require "test_helper"

class ClientTest < Minitest::Test
  include ClientHelpers

  def test_send_builds_request
    c = client([200, { "id" => "em_1" }, { "X-Request-Id" => "req_9" }])
    res = c.emails.send(from: "a@x.com", to: "b@y.com", subject: "Hi", html: "<p>x</p>")
    req = @transport.requests.first
    assert_equal "POST", req.method
    assert_equal "https://app.rampsend.com/api/v1/emails", req.uri.to_s
    assert_equal "Bearer rs_test_secretkey123", req.authorization
    refute req.headers.key?("Authorization")
    assert_equal "application/json", req.headers["Content-Type"]
    assert_match(/\Arampsend-ruby\//, req.headers["User-Agent"])
    assert_match(/\A\h{8}-\h{4}-4\h{3}-\h{4}-\h{12}\z/, req.headers["Idempotency-Key"])
    assert_equal({ "from" => "a@x.com", "to" => "b@y.com", "subject" => "Hi", "html" => "<p>x</p>" }, JSON.parse(req.body))
    assert_equal "em_1", res[:id]
    assert_equal "em_1", res["id"]
    assert_equal "req_9", res.request_id
    assert_equal 200, res.status
  end

  def test_get_uses_query_and_skips_nil
    c = client([200, { "data" => [], "next_cursor" => nil }])
    c.emails.list(limit: 10, status: nil, to: "a b@x.com", created_after: Time.utc(2026, 1, 2, 3, 4, 5))
    uri = @transport.requests.first.uri.to_s
    assert_equal "https://app.rampsend.com/api/v1/emails?limit=10&to=a+b%40x.com&created_after=2026-01-02T03%3A04%3A05Z", uri
    assert_nil @transport.requests.first.body
    refute @transport.requests.first.headers.key?("Idempotency-Key")
  end

  def test_path_params_are_encoded
    c = client([200, {}], [200, {}])
    c.domains.get("a/b c?d#e")
    assert_equal "/api/v1/domains/a%2Fb%20c%3Fd%23e", @transport.requests.first.uri.path
    c.automations.emails.get_variant("f 1", "n/2", "b")
    assert_equal "/api/v1/flows/f%201/messages/n%2F2/variants/b", @transport.requests.last.uri.path
  end

  def test_path_params_reject_traversal_and_empty
    c = client
    assert_raises(ArgumentError) { c.domains.get("..") }
    assert_raises(ArgumentError) { c.domains.get(".") }
    assert_raises(ArgumentError) { c.domains.get("") }
    assert_raises(ArgumentError) { c.domains.get("a\nb") }
    assert_raises(ArgumentError) { c.domains.get(nil) }
    assert_raises(ArgumentError) { c.domains.get({}) }
    assert_empty @transport.requests
  end

  def test_header_params_and_custom_headers
    c = client([200, {}], [200, {}])
    c.emails.batch.send([{ from: "a@x.test", to: "b@x.test", subject: "s", text: "t" }], batch_validation: "permissive", headers: { "X-Trace" => "t1" })
    req = @transport.requests.first
    assert_equal [{ "from" => "a@x.test", "to" => "b@x.test", "subject" => "s", "text" => "t" }], JSON.parse(req.body)
    assert_equal "permissive", req.headers["X-Batch-Validation"]
    assert_equal "t1", req.headers["X-Trace"]
    c.automations.save_draft("f1", { nodes: [] }, if_match: "2026-01-01")
    assert_equal "2026-01-01", @transport.requests.last.headers["If-Match"]
  end

  def test_custom_headers_cannot_override_auth_or_inject
    c = client
    assert_raises(ArgumentError) { c.account.get({}, headers: { "Authorization" => "Bearer other" }) }
    assert_raises(ArgumentError) { c.account.get({}, headers: { "authorization" => "x" }) }
    assert_raises(ArgumentError) { c.account.get({}, headers: { "X-A" => "a\r\nAuthorization: x" }) }
    assert_raises(ArgumentError) { c.account.get({}, headers: { "Bad Name" => "a" }) }
    assert_raises(ArgumentError) { c.account.get({}, headers: { "Idempotency-Key" => "a" }) }
    assert_raises(ArgumentError) { c.account.get({}, headers: { "Content-Type" => "text/plain" }) }
    assert_raises(ArgumentError) { c.account.get({}, headers: { "User-Agent" => "spoof" }) }
    assert_raises(ArgumentError) { c.account.get({}, bogus: 1) }
  end

  def test_query_option_for_body_calls
    c = client([200, {}])
    c.lists.create({ name: "VIP" }, query: { dry: true })
    assert_equal "dry=true", @transport.requests.first.uri.query
  end

  def test_api_key_validation
    assert_raises(Rampsend::ConfigurationError) { Rampsend::Client.new(api_key: "") }
    assert_raises(Rampsend::ConfigurationError) { Rampsend::Client.new(api_key: "rs_test_a b") }
    assert_raises(Rampsend::ConfigurationError) { Rampsend::Client.new(api_key: "rs_test_a\nX-Evil: 1") }
    old = ENV.delete("RAMPSEND_API_KEY")
    assert_raises(Rampsend::ConfigurationError) { Rampsend::Client.new }
    ENV["RAMPSEND_API_KEY"] = "rs_test_fromenv"
    assert_equal "rs_test_fromenv", Rampsend::Client.new.instance_variable_get(:@api_key)
  ensure
    old ? ENV["RAMPSEND_API_KEY"] = old : ENV.delete("RAMPSEND_API_KEY")
  end

  def test_base_url_rules
    ok = ->(u) { Rampsend::Client.new(api_key: "k", base_url: u).base_url }
    assert_equal "http://localhost:3000/api/v1", ok.call("http://localhost:3000/api/v1/")
    assert_equal "http://127.0.0.1:3000/api/v1", ok.call("http://127.0.0.1:3000/api/v1")
    assert_equal "https://example.test/api/v1", ok.call("https://example.test/api/v1")
    %w[http://example.test/api ftp://example.test https://user:pw@example.test https://example.test/?a=1 /relative http://localhost.evil.test].each do |u|
      assert_raises(Rampsend::ConfigurationError, u) { Rampsend::Client.new(api_key: "k", base_url: u) }
    end
  end

  def test_key_is_redacted
    c = client
    refute_includes c.inspect, "secretkey"
    refute_includes c.to_s, "secretkey"
    refute_includes c.instance_variables.inspect, "api_key"
    assert_raises(TypeError) { Marshal.dump(c) }
    req = nil
    c2 = client([200, {}])
    c2.account.get
    req = @transport.requests.first
    refute_includes req.inspect, "secretkey"
    assert_includes req.inspect, "[REDACTED]"
  end

  def test_error_messages_do_not_carry_the_key
    c = client(problem(401, "invalid_api_key", "detail" => "That key is not valid."))
    e = assert_raises(Rampsend::AuthenticationError) { c.account.get }
    refute_includes e.message, "secretkey"
    refute_includes e.inspect, "secretkey"
  end

  def test_unknown_idempotency_option_on_op_without_key
    c = client
    assert_raises(ArgumentError) { c.lists.create({ name: "x" }, idempotency_key: "k") }
  end

  def test_user_idempotency_key_validated
    c = client
    assert_raises(ArgumentError) { c.emails.send({}, idempotency_key: "flow:abc") }
    assert_raises(ArgumentError) { c.emails.send({}, idempotency_key: "a" * 256) }
    assert_raises(ArgumentError) { c.emails.send({}, idempotency_key: "bad\nkey") }
    c2 = client([200, {}])
    c2.emails.send({}, idempotency_key: "order-42")
    assert_equal "order-42", @transport.requests.first.headers["Idempotency-Key"]
  end

  def test_wrong_number_of_ids
    c = client
    assert_raises(ArgumentError) { c.request(Rampsend::Resources::Domains::OPERATIONS[:get], [], {}, {}) }
  end

  def test_default_client
    old = ENV["RAMPSEND_API_KEY"]
    Rampsend.api_key = "rs_test_default"
    assert_equal "rs_test_default", Rampsend.client.instance_variable_get(:@api_key)
  ensure
    Rampsend.api_key = nil
    ENV["RAMPSEND_API_KEY"] = old if old
  end

  def test_every_operation_is_reachable
    index = Rampsend::GeneratedResources::OPERATION_INDEX
    manifest = JSON.parse(File.read(File.expand_path("../spec/manifest.json", __dir__), encoding: "UTF-8"))
    expected_names = manifest["operations"].map { |o| o["name"] }.sort
    assert_equal expected_names, index.map(&:last).sort
    index.each do |path, method, id|
      c = client([200, {}])
      resource = path.reduce(c) { |obj, name| obj.public_send(name) }
      op = resource.class::OPERATIONS.fetch(method)
      args = op.path_params.map { |n| "id-#{n}" }
      resource.public_send(method, *args)
      req = @transport.requests.first
      assert_equal op.http_method, req.method
      expected = op.path.gsub(/\{([^}]+)\}/) { "id-#{Regexp.last_match(1)}" }
      assert_equal "/api/v1#{expected}", req.uri.path, id
    end
  end
end
