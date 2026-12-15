require 'rails_helper'

# LIV: cliente pede para sair (SALIR) no WhatsApp → etiqueta optout-promocoes e evento 'saiu' para o CRM.
RSpec.describe Crm::WhatsappSaidaService do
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

  it 'não faz nada quando a mensagem só contém a palavra' do
    recebida('quiero salir hoy a las 8')
    expect(Crm::Eventos).not_to receive(:push)

    executar(params_texto('quiero salir hoy a las 8'))

    expect(contact.reload.label_list).not_to include('optout-promocoes')
  end

  it 'etiqueta mesmo sem token do CRM, sem enfileirar evento' do
    recebida('SALIR')
    env[:CRM_EVENTOS_TOKEN] = nil

    executar(params_texto('SALIR'))

    expect(contact.reload.label_list).to include('optout-promocoes')
    expect(Redis::Alfred.with { |conn| conn.llen(Crm::Eventos::LISTS[:contato]) }).to eq(0)
  end

  it 'ignora status da Meta' do
    expect(Crm::Eventos).not_to receive(:push)

    executar({ entry: [{ changes: [{ value: { statuses: [{ id: 'wamid.x', status: 'read' }] } }] }] }.with_indifferent_access)
  end
end
