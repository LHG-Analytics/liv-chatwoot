require 'rails_helper'

# LIV (A2): status dos modelos para o CRM pela sincronização de 10 min e pelo webhook da Meta (por WABA).
RSpec.describe Crm::ModelosSyncJob do
  let(:channel) do
    create(:channel_whatsapp, provider: 'whatsapp_cloud', validate_provider_config: false, sync_templates: false,
                              provider_config: { 'api_key' => 'token-da-caixa', 'phone_number_id' => '111', 'business_account_id' => 'waba1' })
  end
  let(:graph) { 'https://graph.facebook.com/v22.0' }
  let(:status_url) { 'https://crm.lhgmoteis.com.br/api/campanhas/modelos/status' }
  let(:modelos) do
    [{ id: '1717', name: 'liv_a', language: 'es', status: 'APPROVED', category: 'MARKETING', quality_score: { score: 'GREEN' },
       rejected_reason: 'NONE' },
     { id: '1718', name: 'liv_b', language: 'es', status: 'REJECTED', category: 'MARKETING', rejected_reason: 'INVALID_FORMAT' }]
  end
  let!(:crm) { stub_request(:post, status_url).to_return(status: 200, body: { ok: true }.to_json, headers: { 'Content-Type' => 'application/json' }) }
  let(:env) { { CRM_EVENTOS_TOKEN: 'token-de-teste' } }

  def json = { 'Content-Type' => 'application/json' }

  def stub_lista(dados)
    stub_request(:get, %r{#{graph}/waba1/message_templates}).with(headers: { 'Authorization' => 'Bearer token-da-caixa' })
                                                            .to_return(status: 200, body: { data: dados }.to_json, headers: json)
  end

  around { |example| with_modified_env(env) { example.run } }

  before do
    allow(Crm::Caixas).to receive(:por_marca).and_return({ 'liv' => channel.inbox.id })
    Redis::Alfred.delete(format(Crm::ModelosStatus::RETRATO, waba: 'waba1'))
  end

  it 'manda ao CRM os modelos da WABA, com motivo, qualidade e categoria; na 2ª vez, só o que mudou' do
    stub_lista(modelos)
    described_class.perform_now

    caixa = channel.inbox.id
    expect(a_request(:post, status_url).with(headers: { 'Authorization' => 'Bearer token-de-teste' }, body: {
                                               modelos: [{ id_meta: '1717', marca: 'liv', caixa: caixa, nome: 'liv_a', idioma: 'es',
                                                           status: 'APPROVED', qualidade: 'GREEN', categoria: 'MARKETING' },
                                                         { id_meta: '1718', marca: 'liv', caixa: caixa, nome: 'liv_b', idioma: 'es',
                                                           status: 'REJECTED', motivo: 'INVALID_FORMAT', categoria: 'MARKETING' }]
                                             })).to have_been_made

    stub_lista([modelos.first.merge(category: 'UTILITY'), modelos.last])
    described_class.perform_now

    expect(a_request(:post, status_url).with(body: { modelos: [{ id_meta: '1717', marca: 'liv', caixa: caixa, nome: 'liv_a', idioma: 'es',
                                                                 status: 'APPROVED', qualidade: 'GREEN', categoria: 'UTILITY' }] }))
      .to have_been_made
    expect(crm).to have_been_requested.twice
  end

  it 'tudo (rake liv:crm:modelos): reenvia todos, mesmo sem mudança' do
    stub_lista(modelos)
    described_class.perform_now
    described_class.perform_now(true)

    expect(crm).to have_been_requested.twice
  end

  it 'manda os componentes da Meta como vieram, para o CRM criar o modelo que não conhece' do
    componentes = [{ type: 'HEADER', format: 'IMAGE' }, { type: 'BODY', text: 'Oi {{1}}', example: { body_text: [['Ana']] } },
                   { type: 'BUTTONS', buttons: [{ type: 'URL', text: 'Reservar', url: 'https://crm.lhgmoteis.com.br/r/{{1}}' }] }]
    stub_lista([modelos.first.merge(components: componentes)])
    described_class.perform_now

    expect(a_request(:post, status_url).with { |req| JSON.parse(req.body)['modelos'].first['componentes'] == JSON.parse(componentes.to_json) })
      .to have_been_made
  end

  it 'CRM fora do ar: não grava o retrato e manda de novo na próxima' do
    stub_lista(modelos)
    stub_request(:post, status_url).to_return(status: 503)
    described_class.perform_now
    described_class.perform_now

    expect(a_request(:post, status_url)).to have_been_made.twice
  end

  context 'without CRM_EVENTOS_TOKEN (desligado)' do
    let(:env) { { CRM_EVENTOS_TOKEN: nil } }

    it 'não consulta a Meta nem o CRM' do
      described_class.perform_now
      expect(a_request(:get, /graph\.facebook\.com/)).not_to have_been_made
      expect(crm).not_to have_been_requested
    end
  end

  describe 'webhook da Meta (Webhooks::WhatsappEventsJob)' do
    def evento(field, value)
      { object: 'whatsapp_business_account', entry: [{ id: 'waba1', changes: [{ field: field, value: value }] }] }
    end

    let(:status_evento) do
      evento('message_template_status_update',
             { event: 'REJECTED', message_template_id: 1717, message_template_name: 'liv_a', message_template_language: 'es',
               reason: 'INCORRECT_CATEGORY' })
    end

    it 'evento de modelo vai para a fila campaign e vira status no CRM, sem passar pelo atendimento' do
      expect(Webhooks::WhatsappEventsJob.new(status_evento).queue_name).to eq('campaign')

      Webhooks::WhatsappEventsJob.perform_now(status_evento)

      expect(a_request(:post, status_url).with(body: { modelos: [{ status: 'REJECTED', motivo: 'INCORRECT_CATEGORY', id_meta: '1717' }] }))
        .to have_been_made
    end

    it 'qualidade e categoria do modelo também viram status' do
      Webhooks::WhatsappEventsJob.perform_now(evento('message_template_quality_update', { new_quality_score: 'YELLOW', message_template_id: 1717 }))
      Webhooks::WhatsappEventsJob.perform_now(evento('template_category_update', { new_category: 'UTILITY', message_template_id: 1717 }))

      expect(a_request(:post, status_url).with(body: { modelos: [{ qualidade: 'YELLOW', id_meta: '1717' }] })).to have_been_made
      expect(a_request(:post, status_url).with(body: { modelos: [{ categoria: 'UTILITY', id_meta: '1717' }] })).to have_been_made
    end

    it 'mensagem e status de envio seguem nas filas de sempre (atendimento intacto)' do
      mensagem = { object: 'whatsapp_business_account', entry: [{ changes: [{ field: 'messages', value: { messages: [{ id: 'wamid.X' }] } }] }] }
      status = { object: 'whatsapp_business_account', entry: [{ changes: [{ field: 'messages', value: { statuses: [{ id: 'wamid.X' }] } }] }] }

      expect(Webhooks::WhatsappEventsJob.new(mensagem).queue_name).to eq('low')
      expect(Webhooks::WhatsappEventsJob.new(status).queue_name).to eq('low')
      expect(Crm::ModelosStatus.webhook?(mensagem)).to be(false)
    end
  end
end
