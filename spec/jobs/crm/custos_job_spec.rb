require 'rails_helper'

# LIV (item d): custo diário da Meta para o CRM. A Meta e o CRM são simulados (WebMock).
RSpec.describe Crm::CustosJob do
  # A factory fixa api_key test_key e business_account_id 123456789 nas caixas whatsapp_cloud.
  let(:channel) { create(:channel_whatsapp, provider: 'whatsapp_cloud', validate_provider_config: false, sync_templates: false) }
  let(:graph) { 'https://graph.facebook.com/v22.0/123456789' }
  let(:crm_url) { 'https://crm.lhgmoteis.com.br/api/campanhas/custos' }
  let(:env) { { CRM_EVENTOS_TOKEN: 'token-de-teste', CRM_CAIXA_POR_MARCA: { liv: channel.inbox.id }.to_json } }
  let(:resposta_crm) { { ok: true, gravados: 3, atualizados: 0, recusados: [] } }
  let!(:crm) { stub_request(:post, crm_url).to_return(status: 200, body: resposta_crm.to_json, headers: json) }
  # 16/12 às 06h de Brasília (09h UTC): janela de 13/12 00h UTC a 16/12 00h UTC.
  let(:campos) do
    "currency,pricing_analytics.start(#{Time.utc(2026, 12, 13).to_i}).end(#{Time.utc(2026, 12, 16).to_i})" \
      '.granularity(DAILY).dimensions(["PRICING_CATEGORY","PRICING_TYPE","COUNTRY"])'
  end

  def json = { 'Content-Type' => 'application/json' }

  def ponto(dia, categoria, tipo, volume, cost)
    { start: Time.utc(2026, 12, dia).to_i, end: Time.utc(2026, 12, dia + 1).to_i, country: 'EC',
      pricing_category: categoria, pricing_type: tipo, volume: volume, cost: cost }
  end

  def stub_meta(pontos, moeda: 'USD')
    stub_request(:get, graph).with(query: { fields: campos }, headers: { 'Authorization' => 'Bearer test_key' })
                             .to_return(status: 200, body: { currency: moeda, id: '123456789',
                                                             pricing_analytics: { data: [{ data_points: pontos }] } }.to_json, headers: json)
  end

  def executar
    travel_to(Time.utc(2026, 12, 16, 9)) { with_modified_env(env) { described_class.perform_now } }
  end

  def linha(dia, categoria, tipo, mensagens, custo)
    { marca: 'liv', dia: dia, pais: 'EC', categoria: categoria, tipo: tipo, mensagens: mensagens, custo: custo, moeda: 'USD' }
  end

  it 'manda uma linha por dia UTC + país + categoria + tipo, com a moeda da WABA, e loga só contagens e totais' do
    stub_meta([ponto(13, 'MARKETING', 'REGULAR', 600, 21.3), ponto(13, 'MARKETING', 'REGULAR', 2, 0.071),
               ponto(14, 'SERVICE', 'FREE_CUSTOMER_SERVICE', 40, 0), ponto(15, 'UTILITY', 'REGULAR', 3, 0.024).merge(country: 'br')])
    allow(Rails.logger).to receive(:info)

    executar

    esperado = [linha('2026-12-13', 'MARKETING', 'REGULAR', 602, 21.371), linha('2026-12-14', 'SERVICE', 'FREE_CUSTOMER_SERVICE', 40, 0.0),
                linha('2026-12-15', 'UTILITY', 'REGULAR', 3, 0.024).merge(pais: 'BR')]
    expect(a_request(:post, crm_url).with(headers: { 'Authorization' => 'Bearer token-de-teste' }, body: { custos: esperado }.to_json))
      .to have_been_made.once
    expect(Rails.logger).to have_received(:info).with(
      'CRM custos: 3 linhas, gravados=3 atualizados=0 recusados=0 | liv 2026-12-13=21.371 USD liv 2026-12-14=0.0 USD liv 2026-12-15=0.024 USD'
    )
  end

  it 'acima do lote, divide os envios e ajusta a posição das recusas' do
    stub_const('Crm::Custos::LOTE', 2)
    stub_meta([ponto(13, 'MARKETING', 'REGULAR', 1, 0.1), ponto(14, 'MARKETING', 'REGULAR', 1, 0.1), ponto(15, 'MARKETING', 'REGULAR', 1, 0.1)])
    lotes = stub_request(:post, crm_url).to_return(status: 200, headers: json,
                                                   body: { ok: true, gravados: 1, atualizados: 0,
                                                           recusados: [{ i: 0, motivo: 'categoria inválida' }] }.to_json)
    allow(Rails.logger).to receive(:warn)

    executar

    expect(lotes).to have_been_requested.twice
    expect(Rails.logger).to have_received(:warn).with('CRM custos: linha 0 recusada (categoria inválida)')
    expect(Rails.logger).to have_received(:warn).with('CRM custos: linha 2 recusada (categoria inválida)')
  end

  it 'sem custo no período: não chama o CRM' do
    stub_meta([])

    executar

    expect(crm).not_to have_been_requested
  end

  it 'erro na Meta ou WABA sem moeda: não manda nada ao CRM' do
    stub_meta([ponto(13, 'MARKETING', 'REGULAR', 1, 0.1)], moeda: nil)

    executar

    expect(crm).not_to have_been_requested
  end

  it 'CRM recusa o corpo (400): só registra o erro, sem estourar' do
    stub_meta([ponto(13, 'MARKETING', 'REGULAR', 1, 0.1)])
    stub_request(:post, crm_url).to_return(status: 400, body: { ok: false }.to_json, headers: json)
    allow(Rails.logger).to receive(:error)

    expect { executar }.not_to raise_error
    expect(Rails.logger).to have_received(:error).with('CRM custos: envio falhou (Crm::Custos::Erro: CRM HTTP 400)')
  end

  it 'sem token do CRM: não consulta nada' do
    env[:CRM_EVENTOS_TOKEN] = nil

    executar

    expect(crm).not_to have_been_requested
  end

  it 'agenda às 06h de Brasília (09h UTC)' do
    cron = YAML.load_file(Rails.root.join('config/schedule.yml')).dig('crm_custos', 'cron')

    expect(Fugit.parse_cron(cron).next_time(Time.utc(2026, 12, 16, 8)).to_t.utc).to eq(Time.utc(2026, 12, 16, 9))
  end
end
