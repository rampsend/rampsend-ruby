# frozen_string_literal: true

# ruby examples/send_email.rb  (needs RAMPSEND_API_KEY)
require "rampsend"

client = Rampsend::Client.new

email = client.emails.send(
  from: "Acme <hello@acme.com>",
  to: "ada@example.com",
  subject: "Welcome aboard",
  html: "<p>Thanks for signing up, Ada.</p>",
  text: "Thanks for signing up, Ada."
)
puts "queued #{email[:id]} (request #{email.request_id})"
