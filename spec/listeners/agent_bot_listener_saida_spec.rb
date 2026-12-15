require 'rails_helper'

# LIV: o pedido de SALIR do cliente no WhatsApp não vai para a IA (bot Lia, webhook do n8n).
describe AgentBotListener do
  let(:listener) { described_class.instance }
  let(:account) { create(:account) }
  let(:channel) do
    create(:channel_whatsapp, account: account, provider: 'whatsapp_cloud', validate_provider_config: false, sync_templates: false)
  end
  let(:inbox) { channel.inbox }
  let(:conversation) { create(:conversation, account: account, inbox: inbox) }
  let(:agent_bot) { create(:agent_bot) }

  before { create(:agent_bot_inbox, inbox: inbox, agent_bot: agent_bot) }

  def evento(conteudo, tipo = :incoming)
    message = create(:message, account: account, inbox: inbox, conversation: conversation, message_type: tipo, content: conteudo)
    Events::Base.new('message.created', Time.zone.now, message: message)
  end

  it 'não manda o SALIR para o bot' do
    expect(AgentBots::WebhookJob).not_to receive(:perform_later)
    listener.message_created(evento('SALIR'))
    listener.message_updated(evento('¡salir!'))
  end

  it 'manda as demais mensagens do cliente para o bot' do
    expect(AgentBots::WebhookJob).to receive(:perform_later).at_least(:once)
    listener.message_created(evento('quiero salir hoy'))
  end
end
