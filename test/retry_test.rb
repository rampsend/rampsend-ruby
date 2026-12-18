# frozen_string_literal: true

require "test_helper"

class RetryTest < Minitest::Test
  include ClientHelpers

  def test_rate_limited_is_retried_with_same_idempotency_key
    c = client(problem(429, "rate_limited"), problem(429, "rate_limited"), [200, { "id" => "e" }])
    assert_equal "e", c.emails.send({ to: "a@b.c" })["id"]
    keys = @transport.requests.map { |r| r.headers["Idempotency-Key"] }
    assert_equal 3, keys.size
    assert_equal 1, keys.uniq.size
    assert_equal 2, @sleeps.size
  end

  def test_gives_up_after_max_retries
    c = client(problem(429, "rate_limited"), problem(429, "rate_limited"), problem(429, "rate_limited"))
    assert_raises(Rampsend::RateLimitError) { c.emails.send({}) }
    assert_equal 3, @transport.requests.size
  end

  def test_max_retries_zero
    c = client(problem(429, "rate_limited"), max_retries: 0)
    assert_raises(Rampsend::RateLimitError) { c.emails.send({}) }
    assert_equal 1, @transport.requests.size
  end

  def test_honours_retry_after
    c = client([429, { "code" => "rate_limited" }, { "Retry-After" => "7" }], [200, {}])
    c.account.get
    assert_equal [7], @sleeps
  end

  def test_retry_after_over_sixty_is_not_retried
    c = client([429, { "code" => "rate_limited" }, { "Retry-After" => "61" }], [200, {}])
    e = assert_raises(Rampsend::RateLimitError) { c.account.get }
    assert_equal 61, e.retry_after
    assert_equal 1, @transport.requests.size
  end

  def test_quota_codes_never_retry
    Rampsend::RateLimitError::QUOTA_CODES.each do |code|
      c = client(problem(429, code), [200, {}])
      e = assert_raises(Rampsend::RateLimitError) { c.account.get }
      assert e.quota_exceeded?
      assert_equal 1, @transport.requests.size, code
    end
  end

  def test_unknown_429_code_not_retried
    c = client(problem(429, "agent_daily_cap"), [200, {}])
    assert_raises(Rampsend::RateLimitError) { c.account.get }
    assert_equal 1, @transport.requests.size
  end

  def test_service_unavailable_retried_even_for_unsafe_post
    c = client(problem(503, "service_unavailable"), [200, {}])
    c.lists.create({ name: "x" })
    assert_equal 2, @transport.requests.size
  end

  def test_idempotency_conflict_retried
    c = client(problem(409, "idempotency_conflict"), [200, {}])
    c.emails.send({})
    assert_equal 2, @transport.requests.size
  end

  def test_other_409_not_retried
    c = client(problem(409, "email_locked"), [200, {}])
    assert_raises(Rampsend::ConflictError) { c.emails.send({}) }
    assert_equal 1, @transport.requests.size
  end

  def test_500_retried_for_get
    c = client(problem(500, "internal_error"), [502, "<html>bad gateway</html>"], [200, {}])
    c.account.get
    assert_equal 3, @transport.requests.size
  end

  def test_500_retried_for_post_with_idempotency_key
    c = client(problem(500, "internal_error"), [200, {}])
    c.emails.send({})
    assert_equal 2, @transport.requests.size
  end

  def test_500_not_retried_for_post_without_idempotency_key
    c = client(problem(500, "internal_error"), [200, {}])
    assert_raises(Rampsend::ServerError) { c.lists.create({ name: "x" }) }
    assert_equal 1, @transport.requests.size
  end

  def test_patch_not_retried_on_500
    c = client(problem(500, "internal_error"), [200, {}])
    assert_raises(Rampsend::ServerError) { c.emails.update("e1", { scheduled_at: nil }) }
    assert_equal 1, @transport.requests.size
  end

  def test_connection_errors
    c = client(Rampsend::ConnectionError.new("down"), [200, {}])
    c.account.get
    assert_equal 2, @transport.requests.size
    c = client(Rampsend::TimeoutError.new("slow"), [200, {}])
    assert_raises(Rampsend::TimeoutError) { c.lists.create({ name: "x" }) }
    assert_equal 1, @transport.requests.size
  end

  def test_4xx_not_retried
    c = client(problem(422, "validation_error"), [200, {}])
    assert_raises(Rampsend::ValidationError) { c.emails.send({}) }
    assert_equal 1, @transport.requests.size
  end

  def test_backoff_is_bounded_full_jitter
    c = client
    20.times do |i|
      w = c.__send__(:backoff, i)
      assert_operator w, :>=, 0
      assert_operator w, :<=, 8.0
    end
  end

  %w[abc -5 1.5 tomorrow 99999999999999999999999].each_with_index do |value, i|
    define_method(:"test_unreadable_or_huge_retry_after_not_retried_#{i}") do
      c = client(problem(429, "rate_limited").tap { |r| r << { "retry-after" => value } }, [200, {}])
      assert_raises(Rampsend::RateLimitError) { c.account.get }
      assert_equal 1, @transport.requests.size
      assert_empty @sleeps
    end
  end

  def test_http_date_retry_after_honoured
    date = (Time.now + 5).httpdate
    c = client(problem(503, "service_unavailable").tap { |r| r << { "retry-after" => date } }, [200, {}])
    c.account.get
    assert_equal 2, @transport.requests.size
    assert_operator @sleeps.first, :<=, 6
  end
end
