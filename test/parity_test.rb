# frozen_string_literal: true

require_relative "test_helper"

class ParityTest < Minitest::Test
  include ClientHelpers

  def test_text_response_is_a_string
    c = client([200, "email,status\nada@example.com,ok\n", { "Content-Type" => "text/csv" }])
    csv = c.imports.get_results_csv("imp_1")
    assert_kind_of String, csv
    assert_equal "email,status\nada@example.com,ok\n", csv
    assert @transport.requests.last.headers["Accept"].start_with?("text/csv")
  end

  def test_text_operation_still_parses_json_errors
    c = client(problem(404, "not_found"))
    err = assert_raises(Rampsend::NotFoundError) { c.migrations.get_issues_csv("m_1") }
    assert_equal "not_found", err.code
  end

  def test_long_poll_stretches_the_timeout_and_the_caller_wins
    ok = [200, { "messages" => [] }]
    c = client(ok, ok, ok, ok, ok, timeout: 5)
    c.inboxes.wait_for_messages("in_1", { timeout: 40 })
    assert_in_delta 55.0, @transport.requests.last.read_timeout
    c.inboxes.wait_for_messages("in_1")
    assert_in_delta 40.0, @transport.requests.last.read_timeout, 0.001, "default 25 s + 15 s"
    c.inboxes.wait_for_messages("in_1", { "timeout" => 999 })
    assert_in_delta 65.0, @transport.requests.last.read_timeout, 0.001, "clamped to 50 s"
    c.inboxes.wait_for_messages("in_1", { timeout: 40 }, { timeout: 3 })
    assert_in_delta 3.0, @transport.requests.last.read_timeout, 0.001, "the caller's timeout wins"
    c.inboxes.list
    assert_in_delta 5.0, @transport.requests.last.read_timeout
  end

  def test_two_step_answer_is_a_success_and_never_auto_confirmed
    c = client([202, { "action_required" => "confirm", "summary" => ["Send to 1,204 people"], "counts" => { "recipients" => 1204 },
                       "confirm_token" => "ct_123", "expires_at" => "2026-12-18T17:00:00Z", "confirmed" => false }])
    first = c.campaigns.send("c1")
    assert first.confirmation_required?
    conf = first.confirmation
    assert_equal "ct_123", conf.confirm_token
    assert_equal ["Send to 1,204 people"], conf.summary
    assert_equal 1, @transport.requests.size, "the SDK must not confirm by itself"

    @transport.push([200, { "id" => "c1", "status" => "sending", "recipients" => 1204 }])
    second = c.campaigns.send("c1", { confirm_token: conf.confirm_token })
    refute second.confirmation_required?
    assert_equal "sending", second[:status]
    assert_equal "ct_123", JSON.parse(@transport.requests.last.body)["confirm_token"]
  end
end
