# frozen_string_literal: true

require "net/http"
require "openssl"
require "uri"

module Rampsend
  module Transport
    # What the client hands a transport. `headers` never hold the Authorization header: a
    # transport reads it from #authorization (or gets every header from #headers_with_auth) and
    # must never log it. The value lives in a closure, so pp, #to_h, #to_a, #inspect and
    # instance_variables never show it; Marshal and YAML refuse the object.
    Request = Struct.new(:method, :uri, :headers, :body, :open_timeout, :read_timeout, :max_body_bytes, keyword_init: true) do
      def self.build(authorization: nil, **fields)
        req = new(**fields)
        value = authorization.to_s.dup.freeze
        req.instance_variable_set(:@authorization_reader, -> { value })
        req
      end

      # The Authorization header value ("Bearer rs_…"), or nil.
      def authorization
        reader = instance_variable_defined?(:@authorization_reader) ? @authorization_reader : nil
        v = reader&.call
        v.nil? || v.empty? ? nil : v
      end

      # Every header to send, Authorization included. Don't log the result.
      def headers_with_auth
        auth = authorization
        auth ? headers.to_h.merge("Authorization" => auth) : headers.to_h
      end

      def inspect
        "#<Rampsend::Transport::Request #{method} #{uri} headers=#{headers.to_h.inspect}#{authorization ? ' authorization=[REDACTED]' : ''}>"
      end
      alias_method :to_s, :inspect

      def pretty_print(q)
        q.text(inspect)
      end

      def marshal_dump
        raise TypeError, "Rampsend::Transport::Request can't be serialized (it carries the API key)"
      end

      def _dump(_level)
        marshal_dump
      end

      def encode_with(_coder)
        raise TypeError, "Rampsend::Transport::Request can't be serialized (it carries the API key)"
      end
    end

    # What a transport returns. Header names are lower case.
    RawResponse = Struct.new(:status, :headers, :body, keyword_init: true)

    # The default transport: Net::HTTP, TLS peer verification always on, no redirects followed.
    class NetHTTP
      METHODS = {
        "GET" => Net::HTTP::Get, "POST" => Net::HTTP::Post, "PUT" => Net::HTTP::Put,
        "PATCH" => Net::HTTP::Patch, "DELETE" => Net::HTTP::Delete, "HEAD" => Net::HTTP::Head
      }.freeze

      # use_env_proxy: false ignores HTTP(S)_PROXY from the environment (a proxy sees the key).
      def initialize(use_env_proxy: true)
        @use_env_proxy = use_env_proxy
      end

      def call(request)
        uri = request.uri
        http = @use_env_proxy ? Net::HTTP.new(uri.host, uri.port) : Net::HTTP.new(uri.host, uri.port, nil)
        # read_timeout is also the whole attempt's deadline: Net::HTTP's own timeouts only limit
        # each socket read / write, so a server trickling bytes is cut off here.
        total = request.read_timeout&.to_f
        deadline = total ? Process.clock_gettime(Process::CLOCK_MONOTONIC) + total : nil
        http.open_timeout = request.open_timeout
        http.read_timeout = request.read_timeout
        http.write_timeout = request.read_timeout if http.respond_to?(:write_timeout=)
        if uri.scheme == "https"
          http.use_ssl = true
          http.verify_mode = OpenSSL::SSL::VERIFY_PEER
          http.min_version = OpenSSL::SSL::TLS1_2_VERSION if http.respond_to?(:min_version=)
        end

        klass = METHODS.fetch(request.method) { raise ArgumentError, "unsupported method #{request.method}" }
        req = klass.new(uri.request_uri)
        request.headers_with_auth.each { |k, v| req[k] = v }
        req.body = request.body if request.body

        status = nil
        headers = {}
        body = +""
        past_deadline = lambda do
          raise TimeoutError, "request timed out (total)" if deadline && Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        end
        http.start do |conn|
          past_deadline.call
          left = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC) if deadline
          conn.read_timeout = [conn.read_timeout, left].min if left && left.positive?
          conn.request(req) do |res|
            past_deadline.call
            status = res.code.to_i
            res.each_header { |k, v| headers[k.downcase] = v }
            limit = request.max_body_bytes
            if limit && headers["content-length"].to_i > limit
              raise ConnectionError, "response body is larger than #{limit} bytes"
            end
            res.read_body do |chunk|
              past_deadline.call
              body << chunk
              raise ConnectionError, "response body is larger than #{limit} bytes" if limit && body.bytesize > limit
            end
          end
        end
        RawResponse.new(status: status, headers: headers, body: body)
      rescue Net::OpenTimeout, Net::ReadTimeout, Net::WriteTimeout => e
        raise TimeoutError, "request timed out (#{e.class.name.split('::').last})"
      rescue OpenSSL::SSL::SSLError => e
        raise ConnectionError, "TLS error: #{e.message}"
      rescue SocketError, SystemCallError, IOError, EOFError, Net::ProtocolError => e
        raise ConnectionError, "connection failed (#{e.class.name})"
      end
    end
  end
end
