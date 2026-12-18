# frozen_string_literal: true

require_relative "lib/rampsend/version"

Gem::Specification.new do |spec|
  spec.name = "rampsend"
  spec.version = Rampsend::VERSION
  spec.summary = "The official Ruby library for the Rampsend API"
  spec.description = "Send email, manage audiences, automations, inboxes and webhooks with Rampsend. Includes an Action Mailer delivery method for Rails."
  spec.authors = ["Rampsend"]
  spec.homepage = "https://www.rampsend.com/developers"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.0"
  spec.metadata = {
    "homepage_uri" => spec.homepage,
    "documentation_uri" => "https://www.rampsend.com/developers",
    "rubygems_mfa_required" => "true",
    "allowed_push_host" => "https://rubygems.org"
  }

  files = Dir.chdir(__dir__) { `git ls-files -z -- lib README.md REFERENCE.md CHANGELOG.md LICENSE 2>/dev/null`.split("\x0") }
  files = Dir.chdir(__dir__) { Dir["lib/**/*.rb"] + %w[README.md REFERENCE.md CHANGELOG.md LICENSE] } if files.empty?
  spec.files = files
  spec.require_paths = ["lib"]
end
