# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path("../lib", __dir__)
require "rampsend"
require "minitest/autorun"
require "json"

# A transport that records requests and plays back queued answers.
class FakeTransport
  attr_reader :requests

  def initialize(*responses)
    @responses = responses
    @requests = []
  end

  def push(*responses)
    @responses.concat(responses)
    self
  end

  def call(request)
    @requests << request
    r = @responses.shift || raise("no response queued")
    raise r if r.is_a?(Exception)

    status, body, headers = r
    Rampsend::Transport::RawResponse.new(status: status, headers: headers || {}, body: body.is_a?(String) ? body : JSON.generate(body))
  end
end

module ClientHelpers
  def client(*responses, **opts)
    @transport = FakeTransport.new(*responses)
    @sleeps = []
    Rampsend::Client.new(api_key: "rs_test_secretkey123", transport: @transport, sleeper: ->(s) { @sleeps << s }, **opts)
  end

  def problem(status, code, extra = {})
    [status, { "type" => "about:blank", "title" => "Nope", "status" => status, "code" => code, "error" => "Nope" }.merge(extra)]
  end
end
