# LIV (5a e A1/A2): disparos e modelos de WhatsApp feitos pelo CRM, com o Chat Liv como executor (crm-contrato-5a.md).
module Crm::Disparos
  TELEFONE = /\A\+\d{8,15}\z/
  # Quem pediu "No recibir promociones" tem esta etiqueta e não recebe nada de campanha, venha de onde vier.
  OPTOUT_LABEL = Whatsapp::OneoffCampaignService::OPT_OUT_LABEL

  module_function

  def lote_url(disparo_id, lote)
    "#{Crm::Eventos.base_url}/api/disparos/#{disparo_id}/lote?n=#{lote}"
  end

  def resultado_url(disparo_id, lote)
    "#{Crm::Eventos.base_url}/api/disparos/#{disparo_id}/lote/#{lote}/resultado"
  end

  def modelos_status_url
    "#{Crm::Eventos.base_url}/api/campanhas/modelos/status"
  end

  def headers
    { 'Authorization' => "Bearer #{Crm::Eventos.token}", 'Content-Type' => 'application/json' }
  end

  # Graph API da Meta para criar e consultar modelos (versão ajustável sem deploy).
  def graph_url(caminho)
    "#{ENV.fetch('WHATSAPP_CLOUD_BASE_URL', 'https://graph.facebook.com')}/#{ENV.fetch('CRM_META_GRAPH_VERSION', 'v22.0')}/#{caminho}"
  end
end
