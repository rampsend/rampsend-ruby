# frozen_string_literal: true

# app/mailers/receipt_mailer.rb
class ReceiptMailer < ApplicationMailer
  def receipt(order)
    headers["X-Rampsend-Tags"] = "kind=receipt"                      # sent as tags, not as a header
    headers["X-Rampsend-Idempotency-Key"] = "receipt-#{order.id}"    # a retried job won't send twice
    attachments["receipt.pdf"] = order.receipt_pdf
    mail(to: order.email, subject: "Your receipt")
  end
end
