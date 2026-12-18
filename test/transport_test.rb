# frozen_string_literal: true

require "test_helper"
require "socket"

# The real Net::HTTP transport against a tiny local server.
class TransportTest < Minitest::Test
  def serve(response)
    server = TCPServer.new("127.0.0.1", 0)
    @seen = []
    thread = Thread.new do
      loop do
        sock = server.accept
        head = +""
        while (line = sock.gets) && line != "\r\n"
          head << line
        end
        @seen << head
        sock.write(response)
        sock.close
      end
    rescue IOError
      nil
    end
    yield "http://127.0.0.1:#{server.addr[1]}/api/v1"
  ensure
    server&.close
    thread&.kill
  end

  def test_redirect_is_not_followed
    serve("HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:1/steal\r\nContent-Length: 0\r\nConnection: close\r\n\r\n") do |base|
      c = Rampsend::Client.new(api_key: "rs_test_k", base_url: base, max_retries: 0)
      assert_raises(Rampsend::UnexpectedRedirectError) { c.account.get }
      assert_equal 1, @seen.size
      assert_includes @seen.first, "Authorization: Bearer rs_test_k"
      assert_match(%r{\AGET /api/v1/account HTTP/1.1}, @seen.first)
    end
  end

  def test_json_answer
    body = '{"id":"ws_1"}'
    serve("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nX-Request-Id: req_1\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}") do |base|
      res = Rampsend::Client.new(api_key: "rs_test_k", base_url: base).account.get
      assert_equal "ws_1", res[:id]
      assert_equal "req_1", res.request_id
    end
  end

  def test_body_size_cap
    serve("HTTP/1.1 200 OK\r\nContent-Length: 999999999999\r\nConnection: close\r\n\r\n") do |base|
      uri = URI.parse("#{base}/account")
      req = Rampsend::Transport::Request.new(method: "GET", uri: uri, headers: {}, body: nil, open_timeout: 2, read_timeout: 2, max_body_bytes: 1000)
      assert_raises(Rampsend::ConnectionError) { Rampsend::Transport::NetHTTP.new.call(req) }
    end
  end

  def test_connection_refused
    port = TCPServer.open("127.0.0.1", 0) { |s| s.addr[1] }
    c = Rampsend::Client.new(api_key: "rs_test_k", base_url: "http://127.0.0.1:#{port}/api/v1", max_retries: 0)
    e = assert_raises(Rampsend::ConnectionError) { c.account.get }
    refute_includes e.message, "rs_test_k"
  end

  def test_env_proxy_can_be_ignored
    saved = %w[HTTP_PROXY http_proxy NO_PROXY no_proxy].to_h { |k| [k, ENV[k]] }
    %w[NO_PROXY no_proxy].each { |k| ENV.delete(k) }
    ENV["HTTP_PROXY"] = ENV["http_proxy"] = "http://127.0.0.1:9" # nothing listens there
    body = '{"id":"ws_1"}'
    serve("HTTP/1.1 200 OK\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}") do |base|
      direct = Rampsend::Transport::NetHTTP.new(use_env_proxy: false)
      res = Rampsend::Client.new(api_key: "rs_test_k", base_url: base, transport: direct, max_retries: 0).account.get
      assert_equal "ws_1", res[:id]
      # (Net::HTTP never proxies loopback addresses, so the proxied path can't be shown locally.)
    end
  ensure
    saved.each { |k, v| v ? ENV[k] = v : ENV.delete(k) }
  end

  def test_request_never_shows_the_key
    require "pp"
    require "yaml"
    req = Rampsend::Transport::Request.build(authorization: "Bearer rs_test_SECRETKEY", method: "GET", uri: URI("https://example.test/x"),
                                             headers: { "Accept" => "application/json" }, body: nil, open_timeout: 1, read_timeout: 1, max_body_bytes: 10)
    assert_equal "Bearer rs_test_SECRETKEY", req.authorization
    assert_equal "Bearer rs_test_SECRETKEY", req.headers_with_auth["Authorization"]
    shown = [req.inspect, req.to_s, PP.pp(req, +""), req.to_h.inspect, req.to_a.inspect, req.values.inspect,
             req.instance_variables.map { |v| req.instance_variable_get(v).inspect }.join]
    shown.each { |s| refute_includes s, "SECRETKEY" }
    assert_raises(TypeError) { Marshal.dump(req) }
    assert_raises(TypeError) { YAML.dump(req) }
  end

  def test_total_deadline_cuts_off_a_trickling_server
    server = TCPServer.new("127.0.0.1", 0)
    port = server.addr[1]
    thread = Thread.new do
      sock = server.accept
      sock.readpartial(4096)
      sock.write("HTTP/1.1 200 OK\r\nContent-Length: 100\r\nContent-Type: application/json\r\n\r\n")
      20.times do
        sock.write(" ")
        sock.flush
        sleep 0.2
      end
    rescue StandardError
      nil
    ensure
      sock&.close
    end
    req = Rampsend::Transport::Request.build(authorization: "Bearer k", method: "GET", uri: URI("http://127.0.0.1:#{port}/x"),
                                             headers: {}, body: nil, open_timeout: 2, read_timeout: 1, max_body_bytes: 1000)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    e = assert_raises(Rampsend::TimeoutError) { Rampsend::Transport::NetHTTP.new(use_env_proxy: false).call(req) }
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 2.5
    assert_equal "timeout", e.code
  ensure
    thread&.kill
    server&.close
  end
end
