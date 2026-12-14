# LIV (5a): aviso do CRM de que um lote de um disparo de WhatsApp está liberado.
# POST /webhooks/crm/disparos com { disparo_id, canal, marca, lote, de }, sem contato.
# Assinatura (Crm::Assinatura) com o segredo CRM_EXECUTOR_SECRET_WHATSAPP. A marca precisa estar em
# CRM_CAIXA_POR_MARCA. Responde 202 e o Crm::DisparoLoteJob busca e envia o lote na fila campaign.
class Webhooks::CrmDisparosController < ActionController::API
  def create
    return head :service_unavailable if secret.blank?
    return head :unauthorized unless assinatura_valida?

    aviso = corpo
    return head :unprocessable_entity unless aviso_valido?(aviso)

    Crm::DisparoLoteJob.perform_later(aviso['disparo_id'].to_s, aviso['lote'].to_i)
    head :accepted
  end

  private

  def secret
    ENV.fetch('CRM_EXECUTOR_SECRET_WHATSAPP', nil)
  end

  def assinatura_valida?
    Crm::Assinatura.valida?(segredo: secret, timestamp: request.headers['X-CRM-Timestamp'],
                            assinatura: request.headers['X-CRM-Assinatura'], corpo: request.raw_post)
  end

  def corpo
    parsed = JSON.parse(request.raw_post)
    parsed.is_a?(Hash) ? parsed : {}
  rescue JSON::ParserError
    {}
  end

  def aviso_valido?(aviso)
    aviso['canal'] == 'whatsapp' && Crm::Caixas.marca?(aviso['marca']) &&
      aviso['disparo_id'].present? && aviso['lote'].to_i.positive?
  end
end
