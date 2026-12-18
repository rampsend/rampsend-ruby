# frozen_string_literal: true

require "test_helper"

class PaginationTest < Minitest::Test
  include ClientHelpers

  def test_cursor_pages
    c = client([200, { "data" => [{ "id" => 1 }, { "id" => 2 }], "next_cursor" => "c2" }],
               [200, { "data" => [{ "id" => 3 }], "next_cursor" => nil }])
    enum = c.emails.list_all(limit: 2)
    assert_kind_of Enumerator::Lazy, enum
    assert_equal [1, 2, 3], enum.map { |e| e[:id] }.to_a
    assert_equal "limit=2&cursor=c2", @transport.requests.last.uri.query
  end

  def test_lazy_stops_early
    c = client([200, { "data" => [{ "id" => 1 }, { "id" => 2 }], "next_cursor" => "c2" }])
    assert_equal [1], c.emails.list_all.first(1).map { |e| e["id"] }
    assert_equal 1, @transport.requests.size
  end

  def test_response_auto_paging_each
    c = client([200, { "data" => [{ "id" => 1 }], "next_cursor" => "c2" }], [200, { "data" => [{ "id" => 2 }] }])
    page = c.emails.list
    ids = []
    page.auto_paging_each { |e| ids << e["id"] }
    assert_equal [1, 2], ids
  end

  def test_page_style
    c = client([200, { "data" => [{ "id" => 1 }], "page" => 1, "has_more" => true }],
               [200, { "data" => [{ "id" => 2 }], "page" => 2, "has_more" => false }])
    assert_equal [1, 2], c.profiles.list_all.map { |e| e["id"] }.to_a
    assert_equal "page=2", @transport.requests.last.uri.query
  end

  def test_after_style
    c = client([200, { "data" => [{ "id" => 1 }], "next_cursor" => "x" }], [200, { "data" => [], "next_cursor" => nil }])
    assert_equal [1], c.segments.profiles.list_all("s1").map { |e| e["id"] }.to_a
    assert_equal "after=x", @transport.requests.last.uri.query
  end

  def test_repeated_cursor_stops
    c = client([200, { "data" => [{ "id" => 1 }], "next_cursor" => "same" }], [200, { "data" => [{ "id" => 2 }], "next_cursor" => "same" }])
    assert_equal [1, 2], c.emails.list_all.map { |e| e["id"] }.to_a
    assert_equal 2, @transport.requests.size
  end

  def test_page_cap
    pages = (1..5).map { |i| [200, { "data" => [{ "id" => i }], "next_cursor" => "c#{i}" }] }
    c = client(*pages, max_pages: 3)
    assert_raises(Rampsend::PaginationLimitError) { c.emails.list_all.to_a }
    assert_equal 3, @transport.requests.size
  end

  def test_default_page_cap_is_ten_thousand
    assert_equal 10_000, Rampsend::Client::DEFAULT_MAX_PAGES
  end

  def test_not_paginated_response
    c = client([200, {}])
    assert_raises(Rampsend::Error) { c.account.get.auto_paging_each }
  end

  def test_page_style_stops_on_empty_page
    c = client([200, { "data" => [], "page" => 1, "has_more" => true }], [200, { "data" => [], "page" => 2, "has_more" => true }])
    assert_equal [], c.profiles.list_all.to_a
    assert_equal 1, @transport.requests.size
  end
end
