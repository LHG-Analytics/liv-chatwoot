# LIV (A2): status dos modelos de WhatsApp para o CRM, em POST /api/campanhas/modelos/status
# { modelos: [{ id_meta, marca, caixa, nome, idioma, status, motivo, qualidade, categoria, componentes }] } (token de executor do Chat Liv).
# Duas fontes:
# - sincronização a cada 10 min (Crm::ModelosSyncJob): lista os modelos de cada WABA e manda só o que mudou
#   desde a última vez (retrato no Redis);
# - webhook da Meta por WABA (message_template_status_update, message_template_quality_update e
#   template_category_update), que o Webhooks::WhatsappEventsJob desvia para cá, na fila campaign.
# 'componentes' é o array components da Meta como veio, para o CRM criar e ligar à unidade o modelo que não
# conhece; o webhook manda só id_meta e o campo que mudou. Nada é enviado sem o token de eventos.
module Crm::ModelosStatus
  CAMPOS_WEBHOOK = %w[message_template_status_update message_template_quality_update template_category_update].freeze
  RETRATO = 'liv:crm_modelos:%<waba>s'.freeze

  module_function

  def webhook?(params)
    params = (params || {}).with_indifferent_access
    params[:object] == 'whatsapp_business_account' && CAMPOS_WEBHOOK.include?(params.dig(:entry, 0, :changes, 0, :field))
  end

  def do_webhook(params)
    itens = Array(params.with_indifferent_access[:entry]).flat_map { |e| Array(e[:changes]) }.filter_map { |c| item_do_webhook(c) }
    enviar(itens)
  end

  def item_do_webhook(change)
    v = change[:value] || {}
    item = case change[:field]
           when 'message_template_status_update' then { status: v[:event], motivo: motivo(v[:reason]) }
           when 'message_template_quality_update' then { qualidade: v[:new_quality_score] }
           when 'template_category_update' then { categoria: v[:new_category] }
           end
    item&.merge(id_meta: v[:message_template_id].to_s)&.compact
  end

  # Modelos da WABA da caixa que mudaram desde o último retrato (tudo: true manda todos), com a marca e a
  # caixa, para o CRM ligar cada modelo à unidade. A 1ª rodada (sem retrato) manda todos.
  def sincronizar(channel, marca, tudo: false)
    chave = format(RETRATO, waba: channel.provider_config['business_account_id'])
    antes = tudo ? {} : Redis::Alfred.with { |c| c.hgetall(chave) }
    atuais = listar(channel).to_h { |t| [t['id'].to_s, item_do_modelo(t, marca, channel.inbox.id)] }
    enviar_mudancas(chave, atuais.reject { |id, item| antes[id] == item.to_json })
  end

  # Manda em fatias de 200 e só grava no retrato o que o CRM aceitou.
  def enviar_mudancas(chave, mudaram)
    mudaram.each_slice(200).sum do |fatia|
      next 0 unless enviar(fatia.map(&:last))

      Redis::Alfred.with { |c| c.hset(chave, fatia.to_h.transform_values(&:to_json)) }
      fatia.size
    end
  end

  def item_do_modelo(modelo, marca, caixa)
    { id_meta: modelo['id'].to_s, marca: marca, caixa: caixa, nome: modelo['name'], idioma: modelo['language'],
      status: modelo['status'], motivo: motivo(modelo['rejected_reason']), qualidade: modelo.dig('quality_score', 'score'),
      categoria: modelo['category'], componentes: modelo['components'] }.compact
  end

  def listar(channel)
    url = Crm::Disparos.graph_url("#{channel.provider_config['business_account_id']}/message_templates")
    query = { fields: 'id,name,language,status,category,quality_score,rejected_reason,components', limit: 200 }
    modelos = []
    while url
      resposta = HTTParty.get(url, query: query, timeout: 30, headers: { 'Authorization' => "Bearer #{channel.provider_config['api_key']}" })
      raise "Meta HTTP #{resposta.code}" unless resposta.success?

      modelos.concat(Array(resposta['data']))
      url = resposta.dig('paging', 'next')
      query = {}
    end
    modelos
  end

  def motivo(texto)
    texto.presence unless texto.to_s.upcase == 'NONE'
  end

  def enviar(itens)
    return false if itens.empty? || !Crm::Eventos.enabled?

    resposta = HTTParty.post(Crm::Disparos.modelos_status_url, headers: Crm::Disparos.headers, body: { modelos: itens }.to_json, timeout: 30)
    Rails.logger.info "CRM modelos: #{itens.size} status enviados (HTTP #{resposta.code})"
    resposta.success?
  end
end
