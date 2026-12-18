# Rampsend for Ruby

The official Ruby library for the [Rampsend](https://rampsend.com) API: send email, manage profiles, lists, segments, automations, inboxes, webhooks and domains, and read your analytics. It covers every operation in the [API reference](https://rampsend.com/developers) (see [REFERENCE.md](REFERENCE.md)) and includes an Action Mailer delivery method for Rails.

Ruby 3.0 or newer. No runtime dependencies beyond the standard library.

## Install

```ruby
# Gemfile
gem "rampsend"
```

## Quick start

```ruby
require "rampsend"

client = Rampsend::Client.new # reads RAMPSEND_API_KEY

email = client.emails.send(
  from: "Acme <hello@acme.com>",
  to: "ada@example.com",
  subject: "Welcome aboard",
  html: "<p>Thanks for signing up, Ada.</p>"
)
puts email[:id]
```

## Authentication

Create an API key in Rampsend (Developers → API keys) and keep it in `RAMPSEND_API_KEY`, or pass it in: `Rampsend::Client.new(api_key: ...)`. `Rampsend.client` is a shared client built from the same variable (or from `Rampsend.api_key = "..."`).

Keys belong on your servers only. Never ship one inside a browser bundle, mobile app or anything a customer can download.

Client options: `api_key:`, `base_url:` (else `RAMPSEND_BASE_URL`, default `https://app.rampsend.com/api/v1`), `timeout:` (seconds, default 30), `max_retries:` (default 2, at most 5).

### How calls are shaped

Resources mirror the API: `client.emails`, `client.emails.batch`, `client.profiles`, `client.lists`, `client.segments`, `client.automations`, `client.webhooks`, `client.domains`, `client.analytics`, `client.inboxes`, `client.threads` and more. Every method takes the ids in the URL first, then a params Hash (the JSON body; the query string for GET), then options:

```ruby
client.domains.get("domain_id")
client.lists.profiles.add("list_id", profile_ids: ["p1", "p2"])
client.emails.list(limit: 50, status: "delivered", tag: { "plan" => "pro" })
client.emails.send(params, idempotency_key: "order-1042", timeout: 10, max_retries: 0)
```

Options on every call: `idempotency_key:`, `timeout:`, `max_retries:`, `headers:` (extra headers; `Authorization`, `Content-Type` and `User-Agent` can't be replaced) and `query:` (query parameters for a call that also has a body). Some operations take a header of their own: `client.emails.batch.send(list, batch_validation: "permissive")`, `client.automations.save_draft(id, draft, if_match: updated_at)`.

Field names are exactly the API's (`reply_to`, `scheduled_at`). Answers are `Rampsend::Response` objects: read fields with string or symbol keys (`email[:id]`, `email["id"]`, `email.dig(:data, 0)`), plus `status`, `headers` and `request_id`.

## Sending

```ruby
# Up to 100 emails in one call
client.emails.batch.send([
  { from: "hello@acme.com", to: "ada@example.com", subject: "Hi Ada", text: "…" },
  { from: "hello@acme.com", to: "alan@example.com", subject: "Hi Alan", text: "…" }
])

# Attachments (base64) and scheduling
client.emails.send(
  from: "billing@acme.com", to: "ada@example.com", subject: "Your invoice",
  html: "<p>Attached.</p>",
  attachments: [{ filename: "invoice.pdf", content: [File.binread("invoice.pdf")].pack("m0") }],
  scheduled_at: "2027-01-05T09:00:00Z"
)
client.emails.update("email_id", scheduled_at: "2027-01-06T09:00:00Z")
client.emails.cancel("email_id")
```

Bodies over the API's 4,000,000-byte limit are refused before anything is sent (`PayloadTooLargeError`).

**Idempotency.** Calls that accept an `Idempotency-Key` (sending, batch, events, profile upserts, replies…) get a random one per call, reused across that call's retries. Pass your own `idempotency_key:` (an order id, a job id) to make your own retries safe too: the same key with the same body returns the first answer instead of sending twice.

### Rails: Action Mailer

The gem registers a delivery method when Rails is loaded:

```ruby
# config/environments/production.rb
config.action_mailer.delivery_method = :rampsend
config.action_mailer.rampsend_settings = { api_key: ENV["RAMPSEND_API_KEY"] }
```

Without `api_key:` it reads `Rails.application.credentials.rampsend[:api_key]`, then `RAMPSEND_API_KEY`. From, to, cc, bcc, reply-to, subject, both bodies, attachments (inline ones too) and custom headers are sent. Two headers are read and not sent on:

- `X-Rampsend-Tags: kind=receipt, plan=pro` sets tags;
- `X-Rampsend-Idempotency-Key: order-1042` sets the idempotency key (otherwise a random one is used).

After delivery the message carries `X-Rampsend-Email-Id`. See [examples/rails](examples/rails).

## Errors

Every error is a `Rampsend::Error` (also available as `Rampsend::RampsendError`) with `status`, `code`, `message`, `request_id`, `errors` (field problems) and `retry_after`. `code` is the API's stable code, or `network_error`, `timeout` or `invalid_response` for failures on this side.

| Status | Class |
| --- | --- |
| 400, 413, 415, 422 | `ValidationError` (`PayloadTooLargeError` for 413) |
| 401 | `AuthenticationError` |
| 402 | `PaymentRequiredError` |
| 403 | `PermissionError` |
| 404 | `NotFoundError` |
| 409 | `ConflictError` (`ConfirmationRequiredError` for `confirm_required`) |
| 429 | `RateLimitError` (`quota_exceeded?` when a limit was reached) |
| 5xx | `ServerError` |
| no answer | `ConnectionError`, `TimeoutError` |

```ruby
begin
  client.emails.send(params)
rescue Rampsend::RateLimitError => e
  warn "limit: #{e.code}" # a reached limit (e.quota_exceeded?) won't clear by waiting
rescue Rampsend::Error => e
  warn "#{e.code}: #{e.message} (request #{e.request_id})"
end
```

## Retries

A call is retried at most `max_retries` times (default 2, at most 5), with exponential backoff and full jitter (0.5 s base, 8 s cap), or after `Retry-After` when the API sends one:

- `rate_limited`, `recipient_rate_limited`, `service_unavailable` and `idempotency_conflict` are retried, but only when `Retry-After` is absent or at most 60 seconds (a `Retry-After` the SDK can't read, such as a negative number or text, counts as too long, so the call is not retried);
- other server errors and network failures are retried only when repeating the call is safe: GET, PUT and DELETE, or a call carrying an idempotency key;
- reached limits (daily, plan, trial, uploads…) and every other 4xx are never retried. Retrying is never a way around a limit.

## Pagination

List methods return one page. Their `*_all` twin walks every page lazily:

```ruby
client.emails.list_all(status: "bounced").each { |email| puts email[:to] }
client.profiles.list_all.first(500)
client.segments.profiles.list_all("segment_id").each { |p| ... }
```

It stops with `Rampsend::PaginationLimitError` after 10,000 pages (`max_pages:` on the client).

## Webhooks

Verify every delivery before you trust it. Pass the raw request body String exactly as received (parsed JSON is refused, since re-encoding changes the bytes):

```ruby
event = client.webhooks.verify(request.raw_post, request.headers, ENV["RAMPSEND_WEBHOOK_SECRET"])
# or, without a client: Rampsend::Webhook.verify(payload:, headers:, secret:)
case event[:type]
when "email.bounced" then ...
end
```

It follows Standard Webhooks: HMAC-SHA256 over `id.timestamp.body`, any of several `v1` signatures may match (during a secret rotation), constant-time comparison, and deliveries more than 5 minutes old or ahead are refused (`tolerance:`). Failures raise `Rampsend::WebhookVerificationError` with a short reason, never the secret. The event id (`webhook-id`) is stable across retries: store it to drop duplicates. `Rampsend::Webhook.sign` builds valid headers for your own tests.

In Rails, include the controller concern:

```ruby
class RampsendWebhooksController < ActionController::API
  include Rampsend::Rails::WebhookVerification

  def create
    event = rampsend_webhook_event
    # ...
    head :ok
  end
end
```

The secret comes from `credentials.rampsend[:webhook_secret]` or `RAMPSEND_WEBHOOK_SECRET` (or override `rampsend_webhook_secret`). A delivery that fails the check gets a bare 400.

## Two-step changes

Some changes ask for a person's agreement first, in one of two ways. The library never confirms anything by itself and has no helper that chains the two calls.

- Big actions (sending or canceling a campaign, deleting a profile or segment, publishing an automation…) answer every caller with a summary and a `confirm_token` and change nothing. That answer is a normal response: `response.confirmation` returns it (nil when the change was made).
- Smaller destructive changes made through a connected app raise `ConfirmationRequiredError` with `summary` and `confirm_token`.

Either way, show the summary to a person; only after they agree, make the same call again with `confirm_token:` in the params.

```ruby
response = client.campaigns.send(campaign_id)
if (confirmation = response.confirmation)
  ask_a_person(confirmation.summary) &&
    client.campaigns.send(campaign_id, confirm_token: confirmation.confirm_token)
end
```

## Every resource

[REFERENCE.md](REFERENCE.md) lists every method with its HTTP call, generated from the API description. `Rampsend::API_VERSION` names the API version this release was generated from.

CSV downloads (`client.imports.get_results_csv`, `client.migrations.get_issues_csv`) return the text as a String. `client.inboxes.wait_for_messages` holds the request open while it waits, so its timeout stretches to the wait asked for + 15 s unless you pass `timeout:`.

## Security

- Only `https` base URLs are accepted (plain `http` only for `localhost`, `127.0.0.1` and `[::1]`), never with credentials in the URL. TLS certificates are always verified and redirects are never followed, so your key only ever goes to the API.
- The API key never appears in `inspect`, error messages or logs; clients refuse to be serialized. Keys with spaces or line breaks are refused.
- Ids are percent-encoded into URLs, so untrusted input can't reach another endpoint; header values with line breaks are refused.
- No telemetry: the only thing the library says about itself is `User-Agent: rampsend-ruby/<version>`.
- The default transport uses Ruby's `Net::HTTP`, which honours `HTTPS_PROXY` / `HTTP_PROXY` from the environment. A proxy you set there sees your requests, including the key. To ignore them: `Rampsend::Client.new(transport: Rampsend::Transport::NetHTTP.new(use_env_proxy: false))`.
- Each call has a total time limit (`timeout`, 30 s by default) on top of Net::HTTP's per-read limits, so a server that trickles bytes can't hold a call open.
- A custom transport (`transport:`, anything with `call(request)`) gets a `Rampsend::Transport::Request` whose `headers` never hold the key: read it from `request.authorization`, or take every header from `request.headers_with_auth`, and never log either. The request object hides the key from `inspect`, `pp` and `to_h`, and refuses Marshal and YAML.
- `Rampsend::Webhook.verify` refuses secrets shorter than 16 bytes and payloads over 5 MB. A missing or invalid secret raises `Rampsend::WebhookSecretError` (a `WebhookVerificationError`), which the Rails concern answers with 500, like a missing secret, rather than 400.

Found a security issue? Email security@email.rampsend.com rather than opening an issue.

## Differences from the conventions

- `emails.send` and `emails.batch.send` are named after the API action, so on those resource objects they hide Ruby's `Object#send`. The library itself only uses `__send__` / `public_send`.
- Errors use the conventions' names; `PaymentRequiredError` (402) and `PayloadTooLargeError` (413, a `ValidationError`) are extra, more specific classes.
- Auto-pagers are `list_all` methods returning a lazy `Enumerator`; a page response also has `auto_paging_each`.

## Development

```sh
bundle install
bundle exec rake test
```

In Rampsend's main repository, `node sdks/tools/gen-ruby.mjs` regenerates `lib/rampsend/generated`
and `REFERENCE.md` (add `--check` to verify).

## License

MIT, see [LICENSE](LICENSE).

## About this repository

This repository is a read-only mirror. The Rampsend Ruby SDK is developed in Rampsend's main
repository and copied here automatically on every change, so the code you see is exactly what
we ship. Generated folders are written from the Rampsend API description (`spec/` when present);
please don't edit them by hand.

- **Bugs and ideas:** open an issue here. We read every one.
- **Pull requests:** welcome as a way to show a fix. We port it into the main repository and
  credit you; the pull request itself is then closed, because the next sync would overwrite it.
- **Security issues:** never open a public issue. See [SECURITY.md](SECURITY.md).
