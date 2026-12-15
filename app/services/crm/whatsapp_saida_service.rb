# LIV: pedido de saída (opt-out) do cliente no WhatsApp, porte da parte SAIR do Crm::WhatsappEventosService do Chat LHG.
# Mensagem do cliente que é só "SALIR" (texto ou botão de resposta rápida, Crm::Eventos.saida?):
#   - etiqueta optout-promocoes no contato SEMPRE (campanhas do Chat e o executor do CRM pulam);
#   - evento 'saiu' para o CRM, no mesmo formato do Chat LHG: com id_crm se houve campanha do CRM nos últimos 7 dias
#     nesta caixa, senão por telefone, como 'fora-de-campanha' com a marca da caixa (CRM_CAIXA_POR_MARCA).
# A IA (bot Lia) não recebe essa mensagem: ver AgentBotListener. Erros aqui nunca derrubam o processamento da mensagem.
class Crm::WhatsappSaidaService
  pattr_initialize [:channel!, :params!]

  def perform
    payload = value[:messages]&.first
    return if payload.blank? || !Crm::Eventos.saida?(texto(payload))

    message = Message.find_by(source_id: payload[:id], inbox_id: channel.inbox.id)
    return if message.blank? || !message.incoming?

    contact = message.conversation.contact
    contact.add_labels([Crm::Disparos::OPTOUT_LABEL])
    push_saiu(contact, message)
  rescue StandardError => e
    Rails.logger.error "CRM saída: #{e.class}: #{e.message}"
  end

  private

  def value
    @value ||= (params.dig(:entry, 0, :changes, 0, :value) || params).with_indifferent_access
  end

  def texto(payload)
    payload.dig(:text, :body) || payload.dig(:button, :text) || payload.dig(:interactive, :button_reply, :title)
  end

  def push_saiu(contact, message)
    return unless Crm::Eventos.enabled?

    campanha = ultima_campanha_crm(message)
    if campanha
      crm = campanha.additional_attributes['crm']
      Crm::Eventos.push(:id_crm, { id: "#{campanha.source_id}:saiu", campanha: crm['campanha'], id_crm: crm['id_crm'], canal: 'whatsapp',
                                   tipo: 'saiu', em: Crm::Eventos.hora(message.created_at), ref: crm['ref'].to_s })
    elsif contact.phone_number.present?
      Crm::Eventos.push(:contato, { id: "#{message.source_id}:saiu", campanha: 'fora-de-campanha', telefone_e164: contact.phone_number,
                                    canal: 'whatsapp', tipo: 'saiu', em: Crm::Eventos.hora(message.created_at),
                                    marca: Crm::Caixas.marca_da_caixa(channel.inbox.id) }.compact)
    end
  end

  # Última mensagem de campanha do CRM enviada a esse contato nesta caixa, há no máximo 7 dias.
  def ultima_campanha_crm(message)
    Message.joins(:conversation)
           .where(conversations: { contact_id: message.conversation.contact_id }, inbox_id: channel.inbox.id, message_type: :template)
           .where('messages.created_at >= ? AND messages.created_at <= ?', message.created_at - Crm::Eventos::JANELA_RESPOSTA, message.created_at)
           .where("messages.additional_attributes -> 'crm' IS NOT NULL")
           .order(created_at: :desc).first
  end
end
