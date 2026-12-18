# frozen_string_literal: true

# Boots a tiny Rails app in a subprocess (Rails can only be booted once per process) and checks
# that the Railtie registers the :rampsend delivery method with Action Mailer.
require "test_helper"
require "open3"
require "rbconfig"

class RailtieTest < Minitest::Test
  SCRIPT = <<~'RUBY'
    require "rails"
    require "action_mailer/railtie"
    require "rampsend"
    class RampsendTestApp < Rails::Application
      config.eager_load = false
      config.logger = Logger.new(nil)
      config.secret_key_base = "x" * 64
      config.action_mailer.delivery_method = :rampsend
      config.action_mailer.rampsend_settings = { api_key: "rs_test_railtie" }
    end
    RampsendTestApp.initialize!
    m = ActionMailer::Base.delivery_methods.fetch(:rampsend)
    settings = ActionMailer::Base.rampsend_settings
    puts [m.name, settings[:api_key] == "rs_test_railtie", defined?(Rampsend::Rails::Railtie) ? "railtie" : "none"].join(",")
  RUBY

  def test_delivery_method_is_registered
    lib = File.expand_path("../lib", __dir__)
    out, err, status = Open3.capture3(RbConfig.ruby, "-I", lib, "-e", SCRIPT, chdir: __dir__)
    assert status.success?, err
    assert_equal "Rampsend::Rails::DeliveryMethod,true,railtie", out.strip
  end
end
