# Rails quickstart

1. `Gemfile`: `gem "rampsend"`, then `bundle install`.
2. Keys in credentials (`bin/rails credentials:edit`):

   ```yaml
   rampsend:
     api_key: rs_live_...
     webhook_secret: whsec_...
   ```

3. `config/environments/production.rb`: `config.action_mailer.delivery_method = :rampsend`
4. Mailers work as usual; see `mailer.rb` for tags and idempotency keys.
5. Webhooks: `webhooks_controller.rb` plus `post "/webhooks/rampsend", to: "rampsend_webhooks#create"` in `config/routes.rb`.
