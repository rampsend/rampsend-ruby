# frozen_string_literal: true

# app/controllers/rampsend_webhooks_controller.rb
class RampsendWebhooksController < ActionController::API
  include Rampsend::Rails::WebhookVerification # verifies before #create runs; bad signatures get a bare 400

  def create
    event = rampsend_webhook_event
    return head(:ok) if ProcessedWebhook.exists?(event_id: request.headers["webhook-id"]) # retries reuse the id

    case event[:type]
    when "email.bounced" then Bounce.record!(event[:data])
    end
    ProcessedWebhook.create!(event_id: request.headers["webhook-id"])
    head :ok
  end
end
