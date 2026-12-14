# LIV: eventos de campanha por pessoa para o CRM (contrato F3, crm-contrato-f3.md).
# Por enquanto só o executor do 5a usa (evento 'aceito' de cada envio). Os status da Meta (entregue, lido),
# o 'respondeu' e o 'saiu' entram no porte da F3.
# Os eventos vão para uma lista no Redis e o Crm::EventosFlushJob manda em lotes de até 500.
# DESLIGADO enquanto não houver CRM_EVENTOS_TOKEN no ambiente. Nada de telefone ou e-mail em log.
module Crm::Eventos
  LISTS = { id_crm: 'liv:crm_eventos:id_crm', contato: 'liv:crm_eventos:contato' }.freeze
  PATHS = { id_crm: '/api/campanhas/eventos', contato: '/api/campanhas/eventos-contato' }.freeze
  LOTE = 500

  module_function

  def enabled?
    token.present?
  end

  # Token do executor que o CRM gera para o Chat Liv (diferente do token do Chat LHG); aceita os dois nomes.
  def token
    ENV['CRM_EVENTOS_TOKEN'].presence || ENV['CRM_EVENTOS_TOKEN_CHAT'].presence
  end

  def base_url
    ENV.fetch('CRM_EVENTOS_URL', 'https://crm.lhgmoteis.com.br')
  end

  # tipo: :id_crm (evento com "id_crm") ou :contato (evento com "telefone_e164").
  def push(tipo, evento)
    return unless enabled?

    tamanho = Redis::Alfred.with { |conn| conn.rpush(LISTS.fetch(tipo), evento.to_json) }
    Crm::EventosFlushJob.perform_later if tamanho >= LOTE
  end

  def hora(time)
    time.in_time_zone('America/Guayaquil').iso8601
  end
end
