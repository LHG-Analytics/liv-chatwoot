require 'rails_helper'

# LIV (5a): execução de um lote de disparo de WhatsApp do CRM.
RSpec.describe Crm::DisparoLoteJob do
  let(:account) { create(:account) }
  let(:channel) do
    create(:channel_whatsapp, account: account, provider: 'whatsapp_cloud', validate_provider_config: false, sync_templates: false,
                              message_templates: [{ 'name' => 'liv_oferta_dezembro', 'language' => 'es',
                                                    'components' => [{ 'type' => 'BODY', 'text' => '{{1}}, diciembre en Liv!' }] }])
  end
  let(:inbox) { channel.inbox }
  let(:lote_url) { 'https://crm.lhgmoteis.com.br/api/disparos/77/lote?n=1' }
  let(:resultado_url) { 'https://crm.lhgmoteis.com.br/api/disparos/77/lote/1/resultado' }
  let(:meta_url) { %r{graph\.facebook\.com/v13\.0/.+/messages} }
  let(:pessoas) do
    [{ 'id_crm' => 'aaaaaaaaaaaaaaaa', 'contato' => '+593990000001', 'primeiro_nome' => 'Ana' },
     { 'id_crm' => 'bbbbbbbbbbbbbbbb', 'contato' => '+593990000002', 'primeiro_nome' => 'Bia' }]
  end
  let(:lote) do
    { disparo_id: '77', lote: 1, de: 3, campanha: 'liv-diciembre', marca: 'liv', canal: 'whatsapp',
      whatsapp: { modelo: 'liv_oferta_dezembro', idioma: 'es', parametros_corpo: ['primeiro_nome'], botao_codigo: 'k3f9qa' },
      pessoas: pessoas }
  end
  let(:env) { { CRM_EVENTOS_TOKEN: 'token-de-teste', CAMPAIGN_SENDS_PER_MINUTE: '300' } }
  let!(:meta) do
    contador = 0
    stub_request(:post, meta_url).to_return do
      contador += 1
      { status: 200, body: { messages: [{ id: "wamid.#{contador}" }] }.to_json, headers: { 'Content-Type' => 'application/json' } }
    end
  end
  let!(:resultado) do
    stub_request(:post, resultado_url).to_return(status: 200, body: { ok: true }.to_json, headers: { 'Content-Type' => 'application/json' })
  end

  def chave(tipo) = format(described_class::CHAVE, disparo: '77', lote: 1, tipo: tipo)

  def stub_lote(status: 200, body: lote)
    stub_request(:get, lote_url).with(headers: { 'Authorization' => 'Bearer token-de-teste' })
                                .to_return(status: status, body: body.to_json, headers: { 'Content-Type' => 'application/json' })
  end

  around { |example| with_modified_env(env) { example.run } }

  before do
    allow(Crm::Caixas).to receive(:por_marca).and_return({ 'liv' => inbox.id })
    %i[lock resultado enviados falhas].each { |t| Redis::Alfred.delete(chave(t)) }
    Redis::Alfred.delete(Crm::Eventos::LISTS[:id_crm])
  end

  it 'envia o lote com o primeiro nome no corpo, o botão <código>-<id_crm> e o opaque crm:<disparo>:<id_crm>, e grava o resultado' do
    stub_lote
    described_class.perform_now('77', 1)

    expect(a_request(:post, meta_url).with do |req|
      b = JSON.parse(req.body)
      comps = b['template']['components']
      b['to'] == '593990000001' && b['biz_opaque_callback_data'] == 'crm:77:aaaaaaaaaaaaaaaa' &&
        comps.find { |c| c['type'] == 'body' }['parameters'] == [{ 'type' => 'text', 'text' => 'Ana' }] &&
        comps.find { |c| c['type'] == 'button' }['parameters'] == [{ 'type' => 'text', 'text' => 'k3f9qa-aaaaaaaaaaaaaaaa' }]
    end).to have_been_made
    expect(a_request(:post, resultado_url).with(body: { enviados: 2, ids_executor: 2, falhas: [] })).to have_been_made

    message = Message.find_by(source_id: 'wamid.1')
    expect(message.content).to eq('Ana, diciembre en Liv!')
    expect(message.additional_attributes['crm']).to include('campanha' => 'liv-diciembre', 'id_crm' => 'aaaaaaaaaaaaaaaa', 'ref' => 'disparo-77')
    eventos = Redis::Alfred.lrange(Crm::Eventos::LISTS[:id_crm], 0, -1).map { |e| JSON.parse(e) }
    expect(eventos.pluck('id')).to contain_exactly('wamid.1:aceito', 'wamid.2:aceito')
  end

  it "texto fixo inválido no corpo: todos voltam 'parâmetro inválido no corpo' sem chamar a Meta" do
    stub_lote(body: lote.deep_merge(whatsapp: { parametros_corpo: ['primeiro_nome', { texto: 'x' * 61 }] }))
    described_class.perform_now('77', 1)

    expect(meta).not_to have_been_requested
    expect(a_request(:post, resultado_url).with(body: { enviados: 0, ids_executor: 0,
                                                        falhas: [{ id_crm: 'aaaaaaaaaaaaaaaa', motivo: 'parâmetro inválido no corpo' },
                                                                 { id_crm: 'bbbbbbbbbbbbbbbb', motivo: 'parâmetro inválido no corpo' }] }))
      .to have_been_made
  end

  it "quem tem a etiqueta optout-promocoes não recebe e volta como falha 'optout no chat'" do
    create(:contact, account: account, phone_number: '+593990000002').add_labels(['optout-promocoes'])
    stub_lote
    described_class.perform_now('77', 1)

    expect(meta).to have_been_requested.once
    expect(a_request(:post, resultado_url).with(body: { enviados: 1, ids_executor: 1,
                                                        falhas: [{ id_crm: 'bbbbbbbbbbbbbbbb', motivo: 'optout no chat' }] })).to have_been_made
    falha = eventos_crm.find { |e| e['tipo'] == 'falha' }
    expect(falha).to include('id' => 'disparo-77:bbbbbbbbbbbbbbbb:falha', 'id_crm' => 'bbbbbbbbbbbbbbbb', 'codigo' => 'optout_chat',
                             'campanha' => 'liv-diciembre', 'ref' => 'disparo-77')
  end

  def eventos_crm = Redis::Alfred.lrange(Crm::Eventos::LISTS[:id_crm], 0, -1).map { |e| JSON.parse(e) }

  it "parâmetro inválido volta só no resultado, sem evento 'falha'" do
    stub_lote(body: lote.merge(pessoas: [pessoas.first.merge('contato' => '0990000001')]))
    described_class.perform_now('77', 1)

    expect(eventos_crm).to be_empty
  end

  it "erro de rede no envio: evento 'falha' com codigo sem_retorno_meta" do
    stub_request(:post, meta_url).to_timeout
    stub_lote(body: lote.merge(pessoas: pessoas.first(1)))
    described_class.perform_now('77', 1)

    expect(eventos_crm.pluck('codigo')).to eq(['sem_retorno_meta'])
  end

  it 'erro da Meta vira falha com o código, sem contato, e não deixa mensagem na conversa' do
    stub_request(:post, meta_url).to_return(status: 400, body: { error: { code: 131_026, message: 'Message undeliverable' } }.to_json,
                                            headers: { 'Content-Type' => 'application/json' })
    stub_lote(body: lote.merge(pessoas: pessoas.first(1)))
    described_class.perform_now('77', 1)

    expect(a_request(:post, resultado_url).with(body: { enviados: 0, ids_executor: 0,
                                                        falhas: [{ id_crm: 'aaaaaaaaaaaaaaaa', motivo: '131026: Message undeliverable' }] }))
      .to have_been_made
    expect(eventos_crm).to contain_exactly(include('tipo' => 'falha', 'codigo' => '131026', 'id' => 'disparo-77:aaaaaaaaaaaaaaaa:falha'))
    # Recusado pela Meta: rollback, sem mensagem sem source_id na conversa (o SendReplyJob a mandaria como texto).
    expect(Message.where(message_type: :template)).to be_empty
  end

  it 'retomada: quem já foi enviado neste lote não recebe de novo' do
    Redis::Alfred.with { |c| c.sadd(chave(:enviados), 'aaaaaaaaaaaaaaaa') }
    stub_lote
    described_class.perform_now('77', 1)

    expect(meta).to have_been_requested.once
    expect(a_request(:post, resultado_url).with(body: { enviados: 2, ids_executor: 2, falhas: [] })).to have_been_made
  end

  context 'with modelo com cabeçalho de imagem' do
    before do
      channel.update_column(:message_templates, [{ 'name' => 'liv_oferta_dezembro', 'language' => 'es', # rubocop:disable Rails/SkipsModelValidations
                                                   'components' => [{ 'type' => 'HEADER', 'format' => 'IMAGE' },
                                                                    { 'type' => 'BODY', 'text' => '{{1}}, diciembre en Liv!' }] }])
    end

    it "lote sem cabecalho: todos voltam 'modelo pede imagem' e a Meta não é chamada" do
      stub_lote
      described_class.perform_now('77', 1)

      expect(meta).not_to have_been_requested
      expect(a_request(:post, resultado_url).with(body: { enviados: 0, ids_executor: 0,
                                                          falhas: [{ id_crm: 'aaaaaaaaaaaaaaaa', motivo: 'modelo pede imagem' },
                                                                   { id_crm: 'bbbbbbbbbbbbbbbb', motivo: 'modelo pede imagem' }] }))
        .to have_been_made
    end

    it 'lote com cabecalho: envia com a imagem no header' do
      stub_lote(body: lote.deep_merge(whatsapp: { cabecalho: { tipo: 'image', url: 'https://crm.lhgmoteis.com.br/m/liv.jpg' } }))
      described_class.perform_now('77', 1)

      expect(a_request(:post, meta_url).with do |req|
        JSON.parse(req.body)['template']['components'].first ==
          { 'type' => 'header', 'parameters' => [{ 'type' => 'image', 'image' => { 'link' => 'https://crm.lhgmoteis.com.br/m/liv.jpg' } }] }
      end).to have_been_made.twice
      expect(a_request(:post, resultado_url).with(body: { enviados: 2, ids_executor: 2, falhas: [] })).to have_been_made
    end
  end

  context 'with ritmo de 1 por minuto' do
    let(:env) { { CRM_EVENTOS_TOKEN: 'token-de-teste', CAMPAIGN_SENDS_PER_MINUTE: '1' } }

    it 'para no limite, reagenda o mesmo lote e ainda não grava resultado' do
      stub_lote
      travel_to(Time.zone.parse('2026-12-11 15:00:10')) do
        expect { described_class.perform_now('77', 1) }.to have_enqueued_job(described_class).with('77', 1)
      end
      expect(meta).to have_been_requested.once
      expect(resultado).not_to have_been_requested
    end
  end

  it '409 (pausado ou já enviado) e 410 (cancelado): não envia nada' do
    stub_lote(status: 409, body: { pausado: true, motivo: 'qualidade' })
    described_class.perform_now('77', 1)
    stub_lote(status: 410, body: { cancelado: true })
    described_class.perform_now('77', 1)

    expect(meta).not_to have_been_requested
    expect(resultado).not_to have_been_requested
  end

  it '425 fora da janela: reagenda para volta_em' do
    volta = 2.hours.from_now.change(usec: 0)
    stub_lote(status: 425, body: { fora_da_janela: true, volta_em: volta.iso8601 })

    expect { described_class.perform_now('77', 1) }.to have_enqueued_job(described_class).with('77', 1).at(volta)
    expect(meta).not_to have_been_requested
  end

  it 'resultado já gravado: um 2º aviso do mesmo lote não faz nada' do
    stub_lote
    described_class.perform_now('77', 1)
    described_class.perform_now('77', 1)

    expect(meta).to have_been_requested.twice
    expect(resultado).to have_been_requested.once
  end

  it 'marca sem caixa em CRM_CAIXA_POR_MARCA: não envia nem grava resultado' do
    allow(Crm::Caixas).to receive(:por_marca).and_return({})
    stub_lote
    described_class.perform_now('77', 1)

    expect(meta).not_to have_been_requested
    expect(resultado).not_to have_been_requested
  end
end
