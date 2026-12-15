# LIV (resultado automático, item a): qualidade e limite diário do número de WhatsApp de cada marca para o CRM.
# POST /api/campanhas/numeros/qualidade { numeros: [{ marca, qualidade, limite_diario }] }, Bearer CRM_EVENTOS_TOKEN.
# No CRM, YELLOW ou RED pausa sozinho os envios de WhatsApp da marca e o limite segura a liberação dos lotes do dia.
# Fonte (token da caixa): GET /<phone_number_id>?fields=quality_rating,messaging_limit_tier. Quando o número não traz
# o limite (caso do Liv), GET /<waba>?fields=whatsapp_business_manager_messaging_limit. TIER_UNLIMITED: sem limite_diario.
# Roda de hora em hora (Crm::NumerosQualidadeJob) e logo depois do webhook phone_number_quality_update da Meta.
module Crm::NumerosQualidade
  CAMINHO = '/api/campanhas/numeros/qualidade'.freeze
  CAMPO_WEBHOOK = 'phone_number_quality_update'.freeze
  QUALIDADES = %w[GREEN YELLOW RED].freeze
  LIMITES = { 'TIER_250' => 250, 'TIER_1K' => 1_000, 'TIER_2K' => 2_000, 'TIER_5K' => 5_000, 'TIER_10K' => 10_000,
              'TIER_100K' => 100_000 }.freeze
  TIMEOUT = 15

  class Erro < StandardError; end

  module_function

  def webhook?(params)
    params = (params || {}).with_indifferent_access
    params[:object] == 'whatsapp_business_account' && params.dig(:entry, 0, :changes, 0, :field) == CAMPO_WEBHOOK
  end

  # { marca, qualidade, limite_diario } do número da caixa (limite_diario fora quando ilimitado ou desconhecido).
  def item(channel, marca)
    numero = graph(channel, channel.provider_config['phone_number_id'], 'quality_rating,messaging_limit_tier')
    tier = numero['messaging_limit_tier'].presence || limite_da_waba(channel)
    qualidade = numero['quality_rating'].to_s.upcase
    { marca: marca, qualidade: QUALIDADES.include?(qualidade) ? qualidade : 'UNKNOWN', limite_diario: LIMITES[tier.to_s.upcase] }.compact
  end

  # O limite do Liv está na WABA (whatsapp_business_manager_messaging_limit), não no número.
  def limite_da_waba(channel)
    campo = 'whatsapp_business_manager_messaging_limit'
    graph(channel, channel.provider_config['business_account_id'], campo)[campo]
  end

  def enviar(itens)
    response = HTTParty.post("#{Crm::Eventos.base_url}#{CAMINHO}", body: { numeros: itens }.to_json, timeout: TIMEOUT,
                                                                   headers: Crm::Disparos.headers)
    raise Erro, "CRM HTTP #{response.code}" unless response.success?

    response.code
  end

  def graph(channel, id, campos)
    resposta = HTTParty.get(Crm::Disparos.graph_url(id.to_s), query: { fields: campos }, timeout: TIMEOUT,
                                                              headers: { 'Authorization' => "Bearer #{channel.provider_config['api_key']}" })
    raise Erro, "Meta HTTP #{resposta.code}" unless resposta.success? && resposta.parsed_response.is_a?(Hash)

    resposta.parsed_response
  end
end
