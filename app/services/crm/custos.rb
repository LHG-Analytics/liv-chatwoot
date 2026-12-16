# LIV (resultado automático, item d): custo diário das mensagens de WhatsApp de cada WABA da marca para o CRM.
# Fonte (token da caixa): GET /<waba>?fields=currency,pricing_analytics.start().end().granularity(DAILY)
#   .dimensions(["PRICING_CATEGORY","PRICING_TYPE","COUNTRY"]) -> data_points { start, country, pricing_category,
#   pricing_type, volume, cost }. O dia é o bloco DAILY da Meta (UTC); a moeda é a da WABA.
# Destino: POST /api/campanhas/custos { custos: [{ marca, dia, pais, categoria, tipo, mensagens, custo, moeda }] },
# Bearer do mesmo token dos eventos. Chave marca+dia+pais+categoria+tipo: reenviar substitui, então mandar os últimos
# 3 dias todo dia é seguro. Até 500 linhas por envio. Sem dado de pessoa; log só com contagens e recusas.
module Crm::Custos
  CAMINHO = '/api/campanhas/custos'.freeze
  DIMENSOES = '["PRICING_CATEGORY","PRICING_TYPE","COUNTRY"]'.freeze
  DIAS = 3
  LOTE = 500
  TIMEOUT = 30

  Erro = Class.new(StandardError)

  module_function

  # Os últimos DIAS dias UTC completos (às 06h de Brasília, 09h UTC, o dia UTC de hoje ainda está pela metade).
  def janela(agora = Time.now.utc)
    fim = agora.utc.beginning_of_day
    [fim - DIAS.days, fim]
  end

  # Linhas do contrato de uma WABA, uma por dia+país+categoria+tipo (somadas, caso a Meta repita a combinação).
  def linhas(channel, marca, inicio, fim)
    analytics = "pricing_analytics.start(#{inicio.to_i}).end(#{fim.to_i}).granularity(DAILY).dimensions(#{DIMENSOES})"
    resposta = Crm::NumerosQualidade.graph(channel, channel.provider_config['business_account_id'], "currency,#{analytics}")
    moeda = resposta['currency'].to_s.upcase
    raise Erro, 'WABA sem moeda' unless moeda.match?(/\A[A-Z]{3}\z/)

    pontos = Array(resposta.dig('pricing_analytics', 'data')).flat_map { |bloco| Array(bloco['data_points']) }
    pontos.group_by { |ponto| chave(ponto) }.map { |chave, grupo| linha(marca, moeda, chave, grupo) }
  end

  def chave(ponto)
    [Time.at(ponto['start'].to_i).utc.to_date.iso8601, ponto['country'].to_s.upcase,
     ponto['pricing_category'].to_s.upcase, ponto['pricing_type'].to_s.upcase]
  end

  def linha(marca, moeda, chave, grupo)
    dia, pais, categoria, tipo = chave
    { marca: marca, dia: dia, pais: pais, categoria: categoria, tipo: tipo,
      mensagens: grupo.sum { |ponto| ponto['volume'].to_i },
      custo: grupo.sum { |ponto| ponto['cost'].to_d }.round(4).to_f, moeda: moeda }
  end

  # Manda em lotes de até LOTE linhas; devolve as contagens somadas e as recusas com a posição na lista inteira.
  def enviar(linhas)
    linhas.each_slice(LOTE).with_index.each_with_object({ gravados: 0, atualizados: 0, recusados: [] }) do |(lote, n), total|
      resposta = post(lote)
      total[:gravados] += resposta['gravados'].to_i
      total[:atualizados] += resposta['atualizados'].to_i
      Array(resposta['recusados']).each { |r| total[:recusados] << { i: r['i'].to_i + (n * LOTE), motivo: r['motivo'].to_s } }
    end
  end

  def post(lote)
    resposta = HTTParty.post("#{Crm::Eventos.base_url}#{CAMINHO}", body: { custos: lote }.to_json, timeout: TIMEOUT,
                                                                   headers: Crm::Disparos.headers)
    raise Erro, "CRM HTTP #{resposta.code}" unless resposta.success? && resposta.parsed_response.is_a?(Hash)

    resposta.parsed_response
  end
end
