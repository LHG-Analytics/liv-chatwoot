require 'rails_helper'

# LIV: eventos de campanha do CRM a partir do webhook da Meta (entregue, lido, respondeu, saiu + etiqueta optout-promocoes).
RSpec.describe Crm::WhatsappEventosService do
  let(:account) { create(:account) }
  let(:channel) do
    create(:channel_whatsapp, account: account, provider: 'whatsapp_cloud', validate_provider_config: false, sync_templates: false)
  end
  let(:inbox) { channel.inbox }
  let(:contact) { create(:contact, account: account, phone_number: '+593990000001') }
  let(:contact_inbox) { create(:contact_inbox, contact: contact, inbox: inbox, source_id: '593990000001') }
  let(:conversation) { create(:conversation, account: account, inbox: inbox, contact: contact, contact_inbox: contact_inbox) }
  let(:env) { { CRM_EVENTOS_TOKEN: 'token-de-teste', CRM_CAIXA_POR_MARCA: { liv: inbox.id }.to_json } }

  def recebida(conteudo, source_id: 'wamid.in1')
    create(:message, account: account, inbox: inbox, conversation: conversation, message_type: :incoming, content: conteudo, source_id: source_id)
  end

  def params_texto(texto, id: 'wamid.in1')
    { object: 'whatsapp_business_account',
      entry: [{ changes: [{ value: { messages: [{ id: id, from: '593990000001', type: 'text', text: { body: texto } }] } }] }] }
      .with_indifferent_access
  end

  def params_botao(texto, id: 'wamid.in1')
    { entry: [{ changes: [{ value: { messages: [{ id: id, from: '593990000001', type: 'button', button: { text: texto, payload: texto } }] } }] }] }
      .with_indifferent_access
  end

  def executar(params)
    with_modified_env(env) { described_class.new(channel: channel, params: params).perform }
  end

  it 'etiqueta o contato e manda o saiu da campanha do CRM quando o botão SALIR vem até 7 dias depois do disparo' do
    create(:message, account: account, inbox: inbox, conversation: conversation, message_type: :template, source_id: 'wamid.camp',
                     created_at: 2.days.ago,
                     additional_attributes: { 'crm' => { 'campanha' => 'liv-diciembre', 'id_crm' => 'aaaaaaaaaaaaaaaa', 'ref' => 'disparo-77' } })
    mensagem = recebida('SALIR')
    expect(Crm::Eventos).to receive(:push).with(:id_crm, {
                                                  id: 'wamid.camp:saiu', campanha: 'liv-diciembre', id_crm: 'aaaaaaaaaaaaaaaa', canal: 'whatsapp',
                                                  tipo: 'saiu', em: Crm::Eventos.hora(mensagem.created_at), ref: 'disparo-77'
                                                })

    executar(params_botao('SALIR'))

    expect(contact.reload.label_list).to include('optout-promocoes')
  end

  it 'manda o saiu por telefone, fora de campanha e com a marca da caixa, quando não houve disparo do CRM' do
    mensagem = recebida('¡Salir!')
    expect(Crm::Eventos).to receive(:push).with(:contato, {
                                                  id: 'wamid.in1:saiu', campanha: 'fora-de-campanha', telefone_e164: '+593990000001',
                                                  canal: 'whatsapp', tipo: 'saiu', em: Crm::Eventos.hora(mensagem.created_at), marca: 'liv'
                                                })

    executar(params_texto('¡Salir!'))

    expect(contact.reload.label_list).to include('optout-promocoes')
  end

  it 'ignora campanha do CRM com mais de 7 dias' do
    create(:message, account: account, inbox: inbox, conversation: conversation, message_type: :template, source_id: 'wamid.velha',
                     created_at: 8.days.ago, additional_attributes: { 'crm' => { 'campanha' => 'velha', 'id_crm' => 'x', 'ref' => 'disparo-1' } })
    recebida('salir')
    expect(Crm::Eventos).to receive(:push).with(:contato, hash_including(campanha: 'fora-de-campanha'))

    executar(params_texto('salir'))
  end

  it 'não etiqueta nem manda nada quando a mensagem só contém a palavra e não houve campanha' do
    recebida('quiero salir hoy a las 8')
    expect(Crm::Eventos).not_to receive(:push)

    executar(params_texto('quiero salir hoy a las 8'))

    expect(contact.reload.label_list).not_to include('optout-promocoes')
  end

  # Caso real (Chat LHG): 'Sair 12:00' era a hora de saída da reserva e tirava o cliente das promoções.
  ['Salir 12:00', 'salir a las 12', '2 - Salir'].each do |frase|
    it "#{frase.inspect} tem número: não é SALIR, não etiqueta nem manda saiu" do
      recebida(frase)
      expect(Crm::Eventos).not_to receive(:push)

      executar(params_texto(frase))

      expect(contact.reload.label_list).not_to include('optout-promocoes')
    end
  end

  it 'etiqueta mesmo sem token do CRM, sem enfileirar evento' do
    recebida('SALIR')
    env[:CRM_EVENTOS_TOKEN] = nil

    executar(params_texto('SALIR'))

    expect(contact.reload.label_list).to include('optout-promocoes')
    expect(Redis::Alfred.with { |conn| conn.llen(Crm::Eventos::LISTS[:contato]) }).to eq(0)
  end

  it 'ignora status de mensagem que não é de campanha do CRM' do
    expect(Crm::Eventos).not_to receive(:push)

    create(:message, account: account, inbox: inbox, conversation: conversation, message_type: :outgoing, source_id: 'wamid.x')

    executar({ entry: [{ changes: [{ value: { statuses: [{ id: 'wamid.x', status: 'read' }] } }] }] }.with_indifferent_access)
  end

  describe 'status e resposta das mensagens de campanha do CRM' do
    let(:crm) { { 'campanha' => 'liv-diciembre', 'id_crm' => 'aaaaaaaaaaaaaaaa', 'ref' => 'disparo-77' } }
    let(:instante) { Time.zone.parse('2026-12-15T10:00:00-05:00') }

    before do
      create(:message, account: account, inbox: inbox, conversation: conversation, message_type: :template, source_id: 'wamid.camp',
                       created_at: 1.day.ago, additional_attributes: { 'crm' => crm })
    end

    def params_status(id, status, errors: nil)
      item = { id: id, status: status, timestamp: instante.to_i.to_s, errors: errors }.compact
      { entry: [{ changes: [{ value: { statuses: [item] } }] }] }.with_indifferent_access
    end

    def evento(id, tipo, time)
      { id: id, campanha: 'liv-diciembre', id_crm: 'aaaaaaaaaaaaaaaa', canal: 'whatsapp', tipo: tipo, em: Crm::Eventos.hora(time), ref: 'disparo-77' }
    end

    it 'delivered vira entregue e read vira lido, com id fixo por wamid e tipo (o CRM ignora repetidos)' do
      expect(Crm::Eventos).to receive(:push).with(:id_crm, evento('wamid.camp:entregue', 'entregue', instante)).twice
      expect(Crm::Eventos).to receive(:push).with(:id_crm, evento('wamid.camp:lido', 'lido', instante))

      executar(params_status('wamid.camp', 'delivered'))
      executar(params_status('wamid.camp', 'delivered'))
      executar(params_status('wamid.camp', 'read'))
    end

    it 'sent vira enviado' do
      expect(Crm::Eventos).to receive(:push).with(:id_crm, evento('wamid.camp:enviado', 'enviado', instante))

      executar(params_status('wamid.camp', 'sent'))
    end

    it 'failed vira falha só com o codigo da Meta (nenhum campo fora do contrato)' do
      expect(Crm::Eventos).to receive(:push).with(:id_crm, evento('wamid.camp:falha', 'falha', instante).merge(codigo: '131026'))

      executar(params_status('wamid.camp', 'failed', errors: [{ code: 131_026, title: 'Message undeliverable' }]))
    end

    it 'failed sem código vai como sem_retorno_meta' do
      expect(Crm::Eventos).to receive(:push).with(:id_crm, evento('wamid.camp:falha', 'falha', instante).merge(codigo: 'sem_retorno_meta'))

      executar(params_status('wamid.camp', 'failed'))
    end

    it 'sem token do CRM não enfileira status' do
      env[:CRM_EVENTOS_TOKEN] = nil

      executar(params_status('wamid.camp', 'read'))

      expect(Redis::Alfred.with { |conn| conn.llen(Crm::Eventos::LISTS[:id_crm]) }).to eq(0)
    end

    it 'resposta comum do cliente vira respondeu da campanha, sem conteúdo e sem etiqueta' do
      mensagem = recebida('¿Hay habitaciones para hoy?')
      expect(Crm::Eventos).to receive(:push).with(:id_crm, evento('wamid.camp:respondeu', 'respondeu', mensagem.created_at))

      executar(params_texto('¿Hay habitaciones para hoy?'))

      expect(contact.reload.label_list).not_to include('optout-promocoes')
    end
  end
end
