# LIV: marca do CRM → caixa de WhatsApp do Chat Liv que envia (um WABA por marca).
# Vem da env CRM_CAIXA_POR_MARCA, em JSON, por exemplo {"liv": 1, "teste": 7}: caixa nova (a de teste da Meta)
# entra sem deploy. Serve ao executor do 5a e, depois, à criação de modelos (/webhooks/crm/modelos).
module Crm::Caixas
  module_function

  def por_marca
    mapa = JSON.parse(ENV.fetch('CRM_CAIXA_POR_MARCA', '{}'))
    return {} unless mapa.is_a?(Hash)

    mapa.to_h { |marca, inbox_id| [marca.to_s, inbox_id.to_i] }.select { |_, inbox_id| inbox_id.positive? }
  rescue JSON::ParserError
    Rails.logger.error 'CRM_CAIXA_POR_MARCA não é um JSON válido'
    {}
  end

  def inbox_id(marca)
    por_marca[marca.to_s]
  end

  def marca?(marca)
    inbox_id(marca).present?
  end

  # Caminho inverso: a marca da caixa (para o 'saiu' fora de campanha).
  def marca_da_caixa(inbox_id)
    por_marca.key(inbox_id.to_i)
  end

  def inbox(marca)
    id = inbox_id(marca)
    Inbox.find_by(id: id) if id
  end
end
