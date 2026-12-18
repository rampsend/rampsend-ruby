# frozen_string_literal: true

require "test_helper"

class ErrorsTest < Minitest::Test
  include ClientHelpers

  CASES = {
    400 => Rampsend::ValidationError, 401 => Rampsend::AuthenticationError, 402 => Rampsend::PaymentRequiredError,
    403 => Rampsend::PermissionError, 404 => Rampsend::NotFoundError, 409 => Rampsend::ConflictError,
    413 => Rampsend::PayloadTooLargeError, 415 => Rampsend::ValidationError, 422 => Rampsend::ValidationError,
    429 => Rampsend::RateLimitError, 500 => Rampsend::ServerError, 418 => Rampsend::APIError
  }.freeze

  def test_status_mapping
    CASES.each do |status, klass|
      c = client(problem(status, "some_code", "detail" => "Because.", "instance" => "req_1"), max_retries: 0)
      e = assert_raises(klass) { c.lists.create({}) }
      assert_instance_of klass, e
      assert_equal status, e.status
      assert_equal "some_code", e.code
      assert_equal "Because.", e.detail
      assert_equal "req_1", e.request_id
      assert_includes e.message, "Because."
    end
  end

  def test_confirmation_required_is_never_auto_confirmed
    c = client([409, { "code" => "confirm_required", "summary" => "Delete 3 labels", "confirm_token" => "ct_abc" }], [200, {}])
    e = assert_raises(Rampsend::ConfirmationRequiredError) { c.inbox_labels.remove("l1") }
    assert_kind_of Rampsend::ConflictError, e
    assert_equal "ct_abc", e.confirm_token
    assert_equal "Delete 3 labels", e.summary
    assert_equal 1, @transport.requests.size
  end

  def test_redirects_are_not_followed
    c = client([302, "", { "Location" => "https://evil.test/" }], [200, {}])
    e = assert_raises(Rampsend::UnexpectedRedirectError) { c.account.get }
    assert_equal 302, e.status
    assert_equal 1, @transport.requests.size
  end

  def test_non_json_error_body
    c = client([500, "<html>oops</html>"], max_retries: 0)
    e = assert_raises(Rampsend::ServerError) { c.lists.create({}) }
    assert_nil e.code
    refute_includes e.message, "<html>"
  end

  def test_request_id_from_header
    c = client([404, { "code" => "not_found" }, { "X-Request-Id" => "req_h" }])
    e = assert_raises(Rampsend::NotFoundError) { c.domains.get("d") }
    assert_equal "req_h", e.request_id
  end
end
