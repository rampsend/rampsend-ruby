# Changelog

All notable changes to this gem are listed here (Keep a Changelog style, SemVer).

## [Unreleased]

## [0.1.0] - not released yet

### Added
- Every operation of API version 2026-12-07, generated from the shared API manifest.
- Retries limited to rate limits, short outages and safe calls; random idempotency keys reused across retries.
- Cursor and page auto-pagination (`list_all`).
- Webhook verification (`client.webhooks.verify`, `Rampsend::Webhook.verify`).
- Rails: Action Mailer delivery method `:rampsend` and a webhook verification concern.
- Full API coverage (308 operations), CSV downloads returned as Strings, long-poll timeouts, and `Response#confirmation` for two-step answers.
