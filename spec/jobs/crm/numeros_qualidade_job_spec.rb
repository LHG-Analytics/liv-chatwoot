require 'rails_helper'

# LIV (item a): qualidade e limite diário do número para o CRM. A Meta e o CRM são simulados (WebMock).
RSpec.describe Crm::NumerosQualidadeJob do
  # A factory fixa api_key test_key, phone_number_id e business_account_id 123456789 nas caixas whatsapp_cloud.
  let(:channel) { create(:channel_whatsapp, provider: 'whatsapp_cloud', validate_provider_config: false, sync_templates: false) }
  let(:graph) { 'https://graph.facebook.com/v22.0/123456789' }
  let(:crm_url) { 'https://crm.lhgmoteis.com.br/api/campanhas/numeros/qualidade' }
  let(:env) { { CRM_EVENTOS_TOKEN: 'token-de-teste', CRM_CAIXA_POR_MARCA: { liv: channel.inbox.id }.to_json } }
  let!(:crm) { stub_request(:post, crm_url).to_return(status: 200, body: { ok: true }.to_json, headers: json) }

  def json = { 'Content-Type' => 'application/json' }

  def stub_numero(corpo)
    stub_request(:get, graph).with(query: { fields: 'quality_rating,messaging_limit_tier' }, headers: { 'Authorization' => 'Bearer test_key' })
                             .to_return(status: 200, body: corpo.to_json, headers: json)
  end

  def stub_waba(tier)
    stub_request(:get, graph).with(query: { fields: 'whatsapp_business_manager_messaging_limit' })
                             .to_return(status: 200, body: { whatsapp_business_manager_messaging_limit: tier }.to_json, headers: json)
  end

  def executar = with_modified_env(env) { described_class.perform_now }

  def enviado(numeros)
    a_request(:post, crm_url).with(headers: { 'Authorization' => 'Bearer token-de-teste' }, body: { numeros: numeros }.to_json)
  end

  it 'sem limite no número (caso do Liv), lê o limite da WABA: TIER_2K vira 2000' do
    stub_numero(quality_rating: 'GREEN', id: '123456789')
    waba = stub_waba('TIER_2K')

    executar

    expect(waba).to have_been_requested
    expect(enviado([{ marca: 'liv', qualidade: 'GREEN', limite_diario: 2000 }])).to have_been_made
  end

  it 'com limite no número, não consulta a WABA' do
    stub_numero(quality_rating: 'YELLOW', messaging_limit_tier: 'TIER_10K')
    waba = stub_waba('TIER_2K')

    executar

    expect(waba).not_to have_been_requested
    expect(enviado([{ marca: 'liv', qualidade: 'YELLOW', limite_diario: 10_000 }])).to have_been_made
  end

  it 'ilimitado ou tier desconhecido: sem limite_diario; qualidade fora da lista vira UNKNOWN' do
    stub_numero(quality_rating: 'NA', messaging_limit_tier: 'TIER_UNLIMITED')

    executar

    expect(enviado([{ marca: 'liv', qualidade: 'UNKNOWN' }])).to have_been_made
  end

  it 'erro na Meta: não manda nada ao CRM' do
    stub_request(:get, graph).with(query: hash_including({})).to_return(status: 500, body: '{}', headers: json)

    executar

    expect(crm).not_to have_been_requested
  end

  it 'sem token do CRM: não consulta nada' do
    env[:CRM_EVENTOS_TOKEN] = nil

    executar

    expect(crm).not_to have_been_requested
  end

  it 'o webhook phone_number_quality_update da Meta dispara o envio na hora, na fila campaign' do
    stub_numero(quality_rating: 'RED', messaging_limit_tier: 'TIER_250')
    params = { object: 'whatsapp_business_account',
               entry: [{ changes: [{ field: 'phone_number_quality_update', value: { event: 'DOWNGRADE', current_limit: 'TIER_250' } }] }] }

    expect(Webhooks::WhatsappEventsJob.new(params).queue_name).to eq('campaign')
    with_modified_env(env) { Webhooks::WhatsappEventsJob.perform_now(params) }

    expect(enviado([{ marca: 'liv', qualidade: 'RED', limite_diario: 250 }])).to have_been_made
  end
end
