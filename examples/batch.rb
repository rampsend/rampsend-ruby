# frozen_string_literal: true

# ruby examples/batch.rb  (needs RAMPSEND_API_KEY)
require "rampsend"

client = Rampsend::Client.new
people = [%w[Ada ada@example.com], %w[Alan alan@example.com]]

result = client.emails.batch.send(
  people.map do |name, address|
    { from: "Acme <hello@acme.com>", to: address, subject: "Hi #{name}", text: "Your report is ready, #{name}." }
  end,
  idempotency_key: "weekly-report-2027-01-04" # a rerun of this job won't send twice
)
puts result.to_h
