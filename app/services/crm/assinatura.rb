# LIV: assinatura das chamadas do CRM ao Chat Liv (5a e, depois, criação de modelos).
# X-CRM-Assinatura = hex(HMAC-SHA256(segredo, X-CRM-Timestamp + "." + corpo)), válida por 5 minutos.
# O timestamp pode vir em segundos ou em milissegundos. Cada rota tem o seu segredo.
module Crm::Assinatura
  JANELA = 5.minutes

  module_function

  def valida?(segredo:, timestamp:, assinatura:, corpo:)
    ts = timestamp.to_s
    assinatura = assinatura.to_s.downcase
    return false if segredo.blank? || ts.blank? || assinatura.blank?

    segundos = ts.to_i > 1_000_000_000_000 ? ts.to_i / 1000 : ts.to_i
    return false if (Time.now.to_i - segundos).abs > JANELA.to_i

    esperado = OpenSSL::HMAC.hexdigest('SHA256', segredo, "#{ts}.#{corpo}")
    ActiveSupport::SecurityUtils.secure_compare(esperado, assinatura)
  end
end
