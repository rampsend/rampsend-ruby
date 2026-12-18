# frozen_string_literal: true


require "securerandom"
require "rampsend"

module Rampsend
  # Rails integration: an Action Mailer delivery method and webhook verification for controllers.
  module Rails
    # Finds a setting: the given settings, then credentials (rampsend: { api_key:, webhook_secret: }),
    # then the environment (RAMPSEND_API_KEY, RAMPSEND_WEBHOOK_SECRET).
    def self.setting(name, settings = {})
      value = settings[name] || settings[name.to_s]
      if value.nil? && defined?(::Rails) && ::Rails.respond_to?(:application) && ::Rails.application.respond_to?(:credentials)
        value = ::Rails.application.credentials.dig(:rampsend, name)
      end
      value || ENV["RAMPSEND_#{name.to_s.upcase}"]
    end

    # Action Mailer delivery method :rampsend.
    #
    #   config.action_mailer.delivery_method = :rampsend
    #   config.action_mailer.rampsend_settings = { api_key: ENV["RAMPSEND_API_KEY"] }
    class DeliveryMethod
      # Header names that carry options to Rampsend instead of going into the email.
      TAGS_HEADER = "X-Rampsend-Tags"
      IDEMPOTENCY_HEADER = "X-Rampsend-Idempotency-Key"
      SKIPPED_HEADERS = %w[
        from to cc bcc reply-to subject date message-id mime-version content-type
        content-transfer-encoding return-path sender received
      ].freeze

      attr_accessor :settings

      def initialize(settings = {})
        @settings = settings || {}
      end

      def deliver!(mail)
        params = self.class.build_params(mail)
        # Your own key from the X-Rampsend-Idempotency-Key header, else a fresh random one (never
        # derived from the message, CONVENTIONS.md §6.7); it is reused across this call's retries.
        key = header_value(mail, IDEMPOTENCY_HEADER) || SecureRandom.uuid
        response = client.emails.send(params, idempotency_key: key)
        mail.header["X-Rampsend-Email-Id"] = response["id"].to_s if response["id"]
        response
      end

      def client
        @client ||= settings[:client] || Rampsend::Client.new(
          api_key: Rampsend::Rails.setting(:api_key, settings),
          **settings.slice(:base_url, :max_retries, :timeout, :open_timeout)
        )
      end

      def inspect
        "#<#{self.class.name}>"
      end

      # Mail::Message -> params for emails.send.
      def self.build_params(mail)
        params = {}
        params[:from] = address_list(mail[:from]).first
        params[:to] = address_list(mail[:to])
        cc = address_list(mail[:cc])
        bcc = address_list(mail[:bcc])
        reply_to = address_list(mail[:reply_to])
        params[:cc] = cc unless cc.empty?
        params[:bcc] = bcc unless bcc.empty?
        params[:reply_to] = reply_to unless reply_to.empty?
        params[:subject] = mail.subject.to_s

        html, text = bodies(mail)
        params[:html] = html if html
        params[:text] = text if text

        headers = {}
        tags = nil
        mail.header.fields.each do |field|
          name = field.name.to_s
          next if SKIPPED_HEADERS.include?(name.downcase)
          next if name.casecmp?(IDEMPOTENCY_HEADER)

          if name.casecmp?(TAGS_HEADER)
            tags = parse_tags(field.value.to_s)
          else
            headers[name] = field.value.to_s
          end
        end
        params[:headers] = headers unless headers.empty?
        params[:tags] = tags if tags && !tags.empty?

        attachments = mail.attachments.map do |a|
          item = { filename: a.filename.to_s, content: [a.decoded].pack("m0"), content_type: a.mime_type.to_s }
          item[:content_id] = a.content_id.to_s.delete("<>") if a.inline? && a.content_id
          item
        end
        params[:attachments] = attachments unless attachments.empty?
        params
      end

      def self.address_list(field)
        return [] if field.nil?

        if field.respond_to?(:display_names) && field.respond_to?(:addresses)
          field.element.addresses.map { |a| a.display_name ? a.format : a.address.to_s }
        else
          Array(field.value).map(&:to_s)
        end
      end

      def self.bodies(mail)
        if mail.multipart?
          html = mail.html_part&.decoded
          text = mail.text_part&.decoded
          [html, text]
        elsif mail.mime_type.to_s == "text/html"
          [mail.decoded, nil]
        else
          [nil, mail.decoded]
        end
      end

      # "name=value, other=value" -> { "name" => "value", ... }
      def self.parse_tags(value)
        value.split(",").each_with_object({}) do |pair, h|
          k, v = pair.split("=", 2).map { |s| s.to_s.strip }
          h[k] = v.to_s unless k.nil? || k.empty?
        end
      end

      private

      def header_value(mail, name)
        field = mail.header[name]
        field&.value&.to_s
      end
    end

    # Controller concern: verifies Rampsend webhooks before the action runs.
    #
    #   class RampsendWebhooksController < ActionController::API
    #     include Rampsend::Rails::WebhookVerification
    #     def create
    #       event = rampsend_webhook_event
    #       head :ok
    #     end
    #   end
    #
    # The secret comes from #rampsend_webhook_secret (override it), credentials
    # rampsend.webhook_secret or RAMPSEND_WEBHOOK_SECRET. A failed check answers 400 with no detail.
    module WebhookVerification
      def self.included(base)
        base.before_action :verify_rampsend_webhook if base.respond_to?(:before_action)
      end

      attr_reader :rampsend_webhook_event

      private

      def rampsend_webhook_secret
        Rampsend::Rails.setting(:webhook_secret)
      end

      def verify_rampsend_webhook
        secret = rampsend_webhook_secret
        if secret.nil? || secret.to_s.empty?
          head :internal_server_error
          return
        end

        @rampsend_webhook_event = Rampsend::Webhook.verify(payload: request.raw_post, headers: request.headers, secret: secret)
      rescue Rampsend::WebhookSecretError
        head :internal_server_error # misconfigured secret: like a missing one, not a bad delivery
      rescue Rampsend::WebhookVerificationError
        head :bad_request
      end
    end

    if defined?(::Rails::Railtie)
      # Registers the :rampsend delivery method with Action Mailer.
      class Railtie < ::Rails::Railtie
        initializer "rampsend.action_mailer", before: "action_mailer.set_configs" do
          ActiveSupport.on_load(:action_mailer) do
            add_delivery_method :rampsend, Rampsend::Rails::DeliveryMethod
          end
        end
      end
    end
  end
end
